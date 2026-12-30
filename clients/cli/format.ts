// How `superagent` prints things: one record per line, `key=value` fields, times relative to a start.

import { UsageError } from './client.ts'

export function line(head: string[], fields: Record<string, unknown>): string {
  const kv = Object.entries(fields)
    .filter(([, v]) => v !== undefined && v !== null && v !== '')
    // One event per line: collapse whitespace inside values (e.g. multi-line HTTP error bodies).
    .map(
      ([k, v]) =>
        `${k}=${(typeof v === 'object' ? JSON.stringify(v) : String(v)).replace(/\s+/g, ' ')}`,
    )
  return [...head, ...kv].join('  ')
}

export function elapsed(ms: number): string {
  if (ms < 60_000) return `+${(ms / 1000).toFixed(1)}s`
  const s = Math.floor(ms / 1000)
  if (s < 3600) return `+${Math.floor(s / 60)}m${String(s % 60).padStart(2, '0')}s`
  return `+${Math.floor(s / 3600)}h${String(Math.floor((s % 3600) / 60)).padStart(2, '0')}m`
}

export function duration(ms: number): string {
  if (ms < 60_000) return `${(ms / 1000).toFixed(1)}s`
  const s = Math.floor(ms / 1000)
  if (s < 3600) return `${Math.floor(s / 60)}m${String(s % 60).padStart(2, '0')}s`
  return `${Math.floor(s / 3600)}h${String(Math.floor((s % 3600) / 60)).padStart(2, '0')}m`
}

export function parseTimeoutSeconds(raw: string): number {
  const trimmed = raw.trim().toLowerCase()
  const m = /^(\d+(?:\.\d+)?)\s*(s|m|h)?$/.exec(trimmed)
  if (!m)
    throw new UsageError(
      `invalid --timeout "${raw}" (expected seconds or duration like 30s, 5m, 1h)`,
    )
  const val = Number(m[1])
  const unit = m[2] ?? 's'
  const mult = unit === 'h' ? 3600 : unit === 'm' ? 60 : 1
  const seconds = val * mult
  if (!Number.isFinite(seconds) || seconds <= 0) {
    throw new UsageError(`invalid --timeout "${raw}" (must be positive)`)
  }
  return seconds
}

export function normalizePlanRef(raw: string): number | string {
  const trimmed = raw.trim()
  const pMatch = /^P-(\d+)$/i.exec(trimmed)
  if (pMatch) return Number(pMatch[1])
  if (/^\d+$/.test(trimmed)) return Number(trimmed)
  return trimmed
}

export function formatCost(costUsd: number): number {
  return Number(costUsd.toFixed(6))
}

export function formatTimestamp(at: number, nowMs = Date.now()): string {
  const d = new Date(at)
  const now = new Date(nowMs)
  const sameDay =
    d.getFullYear() === now.getFullYear() &&
    d.getMonth() === now.getMonth() &&
    d.getDate() === now.getDate()
  const time = d.toTimeString().slice(0, 8)
  if (sameDay) return time
  const date = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
  return `${date} ${time}`
}

export function print(v: unknown): number {
  console.log(JSON.stringify(v, null, 2))
  return 0
}

export function notFound(ref: string, json = false): number {
  if (json) {
    print({
      ok: false,
      code: 'not_found',
      ref,
      error: `nothing found for ${ref}`,
    })
    return 1
  }
  console.error(`nothing found for ${ref}`)
  return 1
}

export function printMessage(ticketId: string, m: { body: string; at: number }) {
  console.log(`[${formatTimestamp(m.at)}] ${ticketId}  ${m.body.replace(/\n/g, '\n    ')}`)
}

export function printActivity(
  ticketId: string,
  a: { kind: string; text?: string | null; at: number },
) {
  const text = (a.text ?? '').replace(/\s+/g, ' ').trim()
  const label = text ? `[${a.kind}] ${text}` : `[${a.kind}]`
  console.log(`[${formatTimestamp(a.at)}] ${ticketId}  ${label}`)
}
