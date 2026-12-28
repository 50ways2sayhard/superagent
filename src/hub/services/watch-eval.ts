// Pure deterministic extraction and condition evaluation for zero-token `mcp_poll` and
// `webhook` external watches. Zero I/O and zero LLM calls.
import { createHash } from 'node:crypto'
import type { McpCallResult, NormalizedWebhookEvent } from '../../domain/integration.ts'
import type { WatchCondition, WebhookWatchSpec } from '../repos/watches.ts'

function walkPath(root: unknown, dotPath: string): unknown {
  const parts = dotPath
    .split('.')
    .map((p) => p.trim())
    .filter(Boolean)
  let cur: unknown = root
  for (const part of parts) {
    if (cur === null || cur === undefined) return undefined
    if (Array.isArray(cur)) {
      const idx = Number(part)
      if (!Number.isInteger(idx) || idx < 0 || idx >= cur.length) return undefined
      cur = cur[idx]
      continue
    }
    if (typeof cur === 'object') {
      cur = (cur as Record<string, unknown>)[part]
      continue
    }
    return undefined
  }
  return cur
}

export function extractMcpResultValue(
  result: Pick<McpCallResult, 'content' | 'structuredContent' | 'rawText'>,
  extractPath?: string,
): unknown {
  let root: unknown = result.structuredContent
  if (root === undefined) {
    const firstText =
      result.content.find((c) => c.type === 'text' && typeof c.text === 'string')?.text ??
      result.rawText
    const trimmed = firstText.trim()
    if (trimmed) {
      try {
        root = JSON.parse(trimmed)
      } catch {
        root = trimmed
      }
    } else {
      root = ''
    }
  }
  if (!extractPath?.trim()) return root
  return walkPath(root, extractPath.trim())
}

export function stringifyExtractedValue(value: unknown): string {
  if (value === undefined) return ''
  if (value === null) return 'null'
  if (typeof value === 'string') return value
  if (typeof value === 'number' || typeof value === 'boolean') return String(value)
  return JSON.stringify(value)
}

export function hashWatchValue(value: unknown): string {
  return createHash('sha256').update(stringifyExtractedValue(value)).digest('hex').slice(0, 16)
}

export function evaluateWatchCondition(
  value: unknown,
  condition: WatchCondition,
  expected: string | undefined,
  prevHash?: string,
): { matched: boolean; valueHash: string; valuePreview: string } {
  const str = stringifyExtractedValue(value)
  const valueHash = hashWatchValue(value)
  const valuePreview = str.length > 300 ? `${str.slice(0, 299)}…` : str

  if (condition === 'changed') {
    // First baseline observation records the hash without emitting a spurious notification.
    return {
      matched: Boolean(prevHash) && prevHash !== valueHash,
      valueHash,
      valuePreview,
    }
  }
  const exp = expected ?? ''
  if (condition === 'equals') {
    return { matched: str === exp, valueHash, valuePreview }
  }
  if (condition === 'not_equals') {
    return { matched: value !== undefined && str !== exp, valueHash, valuePreview }
  }
  if (condition === 'contains') {
    return { matched: str.includes(exp), valueHash, valuePreview }
  }
  return { matched: false, valueHash, valuePreview }
}

export function matchWebhookWatch(spec: WebhookWatchSpec, ev: NormalizedWebhookEvent): boolean {
  const refWanted = spec.artifactRef?.trim()
  const threadWanted = spec.threadId?.trim()
  if (refWanted && ev.artifactRef !== refWanted && !ev.threadId?.endsWith(`:${refWanted}`)) {
    return false
  }
  if (threadWanted && ev.threadId !== threadWanted) {
    return false
  }
  if (
    spec.events &&
    spec.events.length > 0 &&
    !spec.events.includes('any') &&
    !spec.events.includes('*')
  ) {
    if (!spec.events.includes(ev.eventType)) return false
  }
  return true
}
