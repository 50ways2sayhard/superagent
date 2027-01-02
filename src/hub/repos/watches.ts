// SQLite repository for `external_watch`.
import type { SessionTarget } from '../../domain/integration.ts'
import type { Db } from '../store/db.ts'

export type WatchOwnerKind = 'plan' | 'ticket' | 'user'
export type WatchMode = 'mcp_poll' | 'webhook'
export type WatchTriggerMode = 'once' | 'continuous'
export type WatchStatus = 'active' | 'triggered' | 'cancelled'
export type WatchCondition = 'equals' | 'not_equals' | 'contains' | 'changed'

export interface McpPollWatchSpec {
  tool: string
  arguments: Record<string, unknown>
  extractPath?: string
  condition: WatchCondition
  expected?: string
}

export interface WebhookWatchSpec {
  artifactRef?: string
  threadId?: string
  events?: string[]
}

export interface ExternalWatchRecord {
  id: string
  ownerKind: WatchOwnerKind
  ownerId: string
  target: SessionTarget
  integrationId: string
  mode: WatchMode
  label: string
  spec: McpPollWatchSpec | WebhookWatchSpec
  triggerMode: WatchTriggerMode
  status: WatchStatus
  intervalSec: number
  nextPollAt?: number
  lastPollAt?: number
  lastValueHash?: string
  lastError?: string
  createdBy: string
  createdAt: number
  triggeredAt?: number
}

interface RawWatchRow {
  id: string
  owner_kind: string
  owner_id: string
  target_kind: string
  target_id: string
  integration_id: string
  mode: string
  label: string
  spec_json: string
  trigger_mode: string
  status: string
  interval_sec: number
  next_poll_at: number | null
  last_poll_at: number | null
  last_value_hash: string | null
  last_error: string | null
  created_by: string
  created_at: number
  triggered_at: number | null
}

function rowToRecord(row: RawWatchRow): ExternalWatchRecord {
  const target: SessionTarget =
    row.target_kind === 'plan'
      ? { kind: 'plan', planId: Number(row.target_id) }
      : row.target_kind === 'ticket'
        ? { kind: 'ticket', ticketId: row.target_id }
        : { kind: 'main' }
  let spec: McpPollWatchSpec | WebhookWatchSpec = { tool: '', arguments: {}, condition: 'changed' }
  try {
    spec = JSON.parse(row.spec_json) as McpPollWatchSpec | WebhookWatchSpec
  } catch {
    // Keep default fallback.
  }
  return {
    id: row.id,
    ownerKind: row.owner_kind as WatchOwnerKind,
    ownerId: row.owner_id,
    target,
    integrationId: row.integration_id,
    mode: row.mode as WatchMode,
    label: row.label,
    spec,
    triggerMode: row.trigger_mode as WatchTriggerMode,
    status: row.status as WatchStatus,
    intervalSec: row.interval_sec,
    ...(row.next_poll_at !== null ? { nextPollAt: row.next_poll_at } : {}),
    ...(row.last_poll_at !== null ? { lastPollAt: row.last_poll_at } : {}),
    ...(row.last_value_hash ? { lastValueHash: row.last_value_hash } : {}),
    ...(row.last_error ? { lastError: row.last_error } : {}),
    createdBy: row.created_by,
    createdAt: row.created_at,
    ...(row.triggered_at !== null ? { triggeredAt: row.triggered_at } : {}),
  }
}

function targetParts(target: SessionTarget): { kind: string; id: string } {
  if (target.kind === 'plan') return { kind: 'plan', id: String(target.planId) }
  if (target.kind === 'ticket') return { kind: 'ticket', id: target.ticketId }
  return { kind: 'main', id: '' }
}

export function insertExternalWatch(db: Db, rec: ExternalWatchRecord): void {
  const { kind, id } = targetParts(rec.target)
  db.prepare(
    `INSERT INTO external_watch (
      id, owner_kind, owner_id, target_kind, target_id, integration_id, mode, label,
      spec_json, trigger_mode, status, interval_sec, next_poll_at, last_poll_at,
      last_value_hash, last_error, created_by, created_at, triggered_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    rec.id,
    rec.ownerKind,
    rec.ownerId,
    kind,
    id,
    rec.integrationId,
    rec.mode,
    rec.label,
    JSON.stringify(rec.spec),
    rec.triggerMode,
    rec.status,
    rec.intervalSec,
    rec.nextPollAt ?? null,
    rec.lastPollAt ?? null,
    rec.lastValueHash ?? null,
    rec.lastError ?? null,
    rec.createdBy,
    rec.createdAt,
    rec.triggeredAt ?? null,
  )
}

export function getExternalWatchById(db: Db, id: string): ExternalWatchRecord | null {
  const row = db.prepare('SELECT * FROM external_watch WHERE id = ?').get(id) as
    | RawWatchRow
    | undefined
  return row ? rowToRecord(row) : null
}

function buildExternalWatchFilterClauses(opts?: {
  ownerKind?: WatchOwnerKind
  ownerId?: string
  ownerLogin?: string
  integrationId?: string
  mode?: WatchMode
  status?: WatchStatus
}): { where: string; params: (string | number)[] } {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (opts?.ownerKind) {
    clauses.push('owner_kind = ?')
    params.push(opts.ownerKind)
  }
  if (opts?.ownerId !== undefined) {
    clauses.push('owner_id = ?')
    params.push(opts.ownerId)
  }
  if (opts?.ownerLogin !== undefined) {
    clauses.push(
      `(
        (owner_kind = 'user' AND owner_id = ?)
        OR (owner_kind = 'plan' AND EXISTS (SELECT 1 FROM plan p WHERE CAST(p.id AS TEXT) = external_watch.owner_id AND TRIM(p.initiator) = ?))
        OR (owner_kind = 'ticket' AND EXISTS (SELECT 1 FROM ticket t WHERE t.id = external_watch.owner_id AND TRIM(json_extract(t.placement, '$.initiator')) = ?))
      )`,
    )
    clauses.push(
      `(
        (target_kind = 'plan' AND EXISTS (SELECT 1 FROM plan p WHERE CAST(p.id AS TEXT) = external_watch.target_id AND TRIM(p.initiator) = ?))
        OR (target_kind = 'ticket' AND EXISTS (SELECT 1 FROM ticket t WHERE t.id = external_watch.target_id AND TRIM(json_extract(t.placement, '$.initiator')) = ?))
      )`,
    )
    params.push(opts.ownerLogin, opts.ownerLogin, opts.ownerLogin, opts.ownerLogin, opts.ownerLogin)
  }
  if (opts?.integrationId) {
    clauses.push('integration_id = ?')
    params.push(opts.integrationId)
  }
  if (opts?.mode) {
    clauses.push('mode = ?')
    params.push(opts.mode)
  }
  if (opts?.status) {
    clauses.push('status = ?')
    params.push(opts.status)
  }
  const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : ''
  return { where, params }
}

export function listExternalWatches(
  db: Db,
  opts?: {
    ownerKind?: WatchOwnerKind
    ownerId?: string
    ownerLogin?: string
    integrationId?: string
    mode?: WatchMode
    status?: WatchStatus
    limit?: number
  },
): ExternalWatchRecord[] {
  const { where, params } = buildExternalWatchFilterClauses(opts)
  const limit = Math.max(1, Math.min(200, opts?.limit ?? 100))
  params.push(limit)
  const rows = db
    .prepare(`SELECT * FROM external_watch ${where} ORDER BY created_at DESC LIMIT ?`)
    .all(...params) as unknown as RawWatchRow[]
  return rows.map(rowToRecord)
}

export function countExternalWatches(
  db: Db,
  opts?: {
    ownerKind?: WatchOwnerKind
    ownerId?: string
    ownerLogin?: string
    integrationId?: string
    mode?: WatchMode
    status?: WatchStatus
  },
): number {
  const { where, params } = buildExternalWatchFilterClauses(opts)
  const row = db.prepare(`SELECT COUNT(*) AS cnt FROM external_watch ${where}`).get(...params) as
    | { cnt?: number }
    | undefined
  return Number(row?.cnt ?? 0)
}

export function listDueMcpWatches(db: Db, now: number, limit = 20): ExternalWatchRecord[] {
  const rows = db
    .prepare(
      `SELECT * FROM external_watch
       WHERE status = 'active' AND mode = 'mcp_poll' AND (next_poll_at IS NULL OR next_poll_at <= ?)
       ORDER BY COALESCE(next_poll_at, 0) ASC LIMIT ?`,
    )
    .all(now, limit) as unknown as RawWatchRow[]
  return rows.map(rowToRecord)
}

export function listActiveWebhookWatches(db: Db, integrationId: string): ExternalWatchRecord[] {
  const rows = db
    .prepare(
      `SELECT * FROM external_watch
       WHERE status = 'active' AND mode = 'webhook' AND integration_id = ?
       ORDER BY created_at ASC`,
    )
    .all(integrationId) as unknown as RawWatchRow[]
  return rows.map(rowToRecord)
}

export function updateExternalWatchPollState(
  db: Db,
  id: string,
  patch: {
    lastPollAt: number
    nextPollAt?: number | null
    lastValueHash?: string | null
    lastError?: string | null
    status?: WatchStatus
    triggeredAt?: number | null
  },
): boolean {
  const res = db
    .prepare(
      `UPDATE external_watch
       SET last_poll_at = ?,
           next_poll_at = ?,
           last_value_hash = ?,
           last_error = ?,
           status = COALESCE(?, status),
           triggered_at = COALESCE(?, triggered_at)
       WHERE id = ?`,
    )
    .run(
      patch.lastPollAt,
      patch.nextPollAt ?? null,
      patch.lastValueHash ?? null,
      patch.lastError ?? null,
      patch.status ?? null,
      patch.triggeredAt ?? null,
      id,
    )
  return Number(res.changes ?? 0) > 0
}

export function cancelExternalWatchById(db: Db, id: string): boolean {
  const res = db
    .prepare("UPDATE external_watch SET status = 'cancelled' WHERE id = ? AND status = 'active'")
    .run(id)
  return Number(res.changes ?? 0) > 0
}

export function cancelActiveWatchesForOwner(
  db: Db,
  ownerKind: WatchOwnerKind,
  ownerId: string,
): number {
  const res = db
    .prepare(
      "UPDATE external_watch SET status = 'cancelled' WHERE owner_kind = ? AND owner_id = ? AND status = 'active'",
    )
    .run(ownerKind, ownerId)
  return Number(res.changes ?? 0)
}

export function cancelActiveWatchesForIntegration(db: Db, integrationId: string): number {
  const res = db
    .prepare(
      "UPDATE external_watch SET status = 'cancelled' WHERE integration_id = ? AND status = 'active'",
    )
    .run(integrationId)
  return Number(res.changes ?? 0)
}
