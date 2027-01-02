import type { Db } from '../store/db.ts'
import { tableExists } from './kv.ts'
import { forEachStringIdChunk } from './sql.ts'

export type ControlConfirmMode = 'tiered' | 'strict'
export type ControlRiskLevel = 'L1' | 'L2'
export type ControlProposalStatus = 'pending' | 'applied' | 'rejected' | 'expired' | 'stale'

export interface ControlProposalDiffItem {
  field: string
  before?: string
  after?: string
  snippet?: string
}

export interface ControlProposalDiff {
  items: ControlProposalDiffItem[]
  warnings?: string[]
  before?: unknown
  after?: unknown
  sourceTicketId?: string
}

export interface ControlProposalRecord {
  id: string
  triggerId: string
  actor: string
  clientSessionId?: string
  domain: string
  action: string
  riskLevel: ControlRiskLevel
  summary: string
  diff: ControlProposalDiff
  sourceTicketId?: string
  payload: Record<string, unknown>
  baseHash?: string
  status: ControlProposalStatus
  result?: Record<string, unknown>
  createdAt: number
  expiresAt: number
  resolvedAt?: number
  resolvedBy?: string
}

export interface InsertProposalInput {
  id: string
  triggerId: string
  actor: string
  clientSessionId?: string
  domain: string
  action: string
  riskLevel: ControlRiskLevel
  summary: string
  diff: ControlProposalDiff
  payload: Record<string, unknown>
  baseHash?: string
  createdAt: number
  expiresAt: number
}

type ProposalRow = {
  id: string
  trigger_id: string
  actor: string
  client_session_id: string | null
  domain: string
  action: string
  risk_level: string
  summary: string
  diff_json: string
  payload_json: string
  base_hash: string | null
  status: string
  result_json: string | null
  created_at: number
  expires_at: number
  resolved_at: number | null
  resolved_by: string | null
}

function parseJson<T>(raw: string | null, fallback: T): T {
  if (!raw) return fallback
  try {
    return JSON.parse(raw) as T
  } catch {
    return fallback
  }
}

function rowToRecord(row: ProposalRow): ControlProposalRecord {
  const diff = parseJson<ControlProposalDiff>(row.diff_json, { items: [] })
  return {
    id: row.id,
    triggerId: row.trigger_id,
    actor: row.actor,
    ...(row.client_session_id ? { clientSessionId: row.client_session_id } : {}),
    domain: row.domain,
    action: row.action,
    riskLevel: (row.risk_level === 'L1' ? 'L1' : 'L2') as ControlRiskLevel,
    summary: row.summary,
    diff,
    ...(diff.sourceTicketId ? { sourceTicketId: diff.sourceTicketId } : {}),
    payload: parseJson<Record<string, unknown>>(row.payload_json, {}),
    ...(row.base_hash ? { baseHash: row.base_hash } : {}),
    status: row.status as ControlProposalStatus,
    ...(row.result_json ? { result: parseJson<Record<string, unknown>>(row.result_json, {}) } : {}),
    createdAt: row.created_at,
    expiresAt: row.expires_at,
    ...(row.resolved_at !== null ? { resolvedAt: row.resolved_at } : {}),
    ...(row.resolved_by ? { resolvedBy: row.resolved_by } : {}),
  }
}

export function countPendingProposals(db: Db): number {
  if (!tableExists(db, 'control_proposal')) return 0
  return (
    db.prepare("SELECT COUNT(*) n FROM control_proposal WHERE status = 'pending'").get() as {
      n: number
    }
  ).n
}

export function hasActivePendingProposalForSourceTicket(
  db: Db,
  sourceTicketId: string,
  now: number,
): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM control_proposal WHERE status = 'pending' AND expires_at > ? AND json_extract(diff_json, '$.sourceTicketId') = ? LIMIT 1",
    )
    .get(now, sourceTicketId)
}

export function listExpiredPendingProposals(
  db: Db,
  now: number,
): { id: string; sourceTicketId?: string }[] {
  const rows = db
    .prepare(
      "SELECT id, diff_json FROM control_proposal WHERE status = 'pending' AND expires_at <= ?",
    )
    .all(now) as unknown as { id: string; diff_json: string }[]
  return rows.map((row) => {
    const diff = parseJson<ControlProposalDiff>(row.diff_json, { items: [] })
    return {
      id: row.id,
      ...(diff.sourceTicketId ? { sourceTicketId: diff.sourceTicketId } : {}),
    }
  })
}

export function markProposalsExpired(db: Db, ids: string[], resolvedAt: number): void {
  if (ids.length === 0) return
  const upd = db.prepare(
    "UPDATE control_proposal SET status = 'expired', resolved_at = ? WHERE id = ? AND status = 'pending'",
  )
  for (const id of ids) {
    upd.run(resolvedAt, id)
  }
}

export function getProposalById(db: Db, proposalId: string): ControlProposalRecord | null {
  const row = db.prepare('SELECT * FROM control_proposal WHERE id = ?').get(proposalId) as
    | ProposalRow
    | undefined
  return row ? rowToRecord(row) : null
}

export function listProposalsFiltered(
  db: Db,
  opts: { status?: ControlProposalStatus; actor?: string; limit?: number } = {},
): ControlProposalRecord[] {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (opts.status) {
    clauses.push('status = ?')
    params.push(opts.status)
  }
  if (opts.actor) {
    clauses.push('actor = ?')
    params.push(opts.actor)
  }
  const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : ''
  const limit = Math.max(1, Math.min(50, Math.round(opts.limit ?? 20)))
  const rows = db
    .prepare(`SELECT * FROM control_proposal ${where} ORDER BY created_at DESC, rowid DESC LIMIT ?`)
    .all(...params, limit) as unknown as ProposalRow[]
  return rows.map(rowToRecord)
}

export function insertProposal(db: Db, input: InsertProposalInput): void {
  db.prepare(
    `INSERT INTO control_proposal (
      id, trigger_id, actor, client_session_id, domain, action, risk_level,
      summary, diff_json, payload_json, base_hash, status, result_json,
      created_at, expires_at, resolved_at, resolved_by
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', NULL, ?, ?, NULL, NULL)`,
  ).run(
    input.id,
    input.triggerId,
    input.actor,
    input.clientSessionId ?? null,
    input.domain,
    input.action,
    input.riskLevel,
    input.summary,
    JSON.stringify(input.diff),
    JSON.stringify(input.payload),
    input.baseHash ?? null,
    input.createdAt,
    input.expiresAt,
  )
}

export function resolveProposalStatus(
  db: Db,
  input: {
    id: string
    status: 'rejected' | 'expired' | 'stale' | 'applied'
    resolvedAt: number
    resolvedBy?: string
    result?: Record<string, unknown>
    requirePending?: boolean
  },
): void {
  const sets: string[] = ['status = ?', 'resolved_at = ?']
  const params: (string | number | null)[] = [input.status, input.resolvedAt]
  if (input.status === 'applied') {
    sets.push('result_json = ?')
    params.push(input.result ? JSON.stringify(input.result) : null)
  }
  if (input.resolvedBy !== undefined) {
    sets.push('resolved_by = ?')
    params.push(input.resolvedBy)
  }
  const where = input.requirePending ? "id = ? AND status = 'pending'" : 'id = ?'
  params.push(input.id)
  db.prepare(`UPDATE control_proposal SET ${sets.join(', ')} WHERE ${where}`).run(...params)
}

export function getPendingProposalForSourceTicket(
  db: Db,
  sourceTicketId: string,
  nowMs: number,
): { id: string; summary: string } | undefined {
  const row = db
    .prepare(
      "SELECT id, summary FROM control_proposal WHERE status = 'pending' AND expires_at > ? AND json_extract(diff_json, '$.sourceTicketId') = ? ORDER BY created_at DESC, rowid DESC LIMIT 1",
    )
    .get(nowMs, sourceTicketId) as { id: string; summary: string } | undefined
  return row ? { id: row.id, summary: row.summary } : undefined
}

export function listPendingProposalsBySourceTicket(
  db: Db,
  nowMs: number,
): Map<string, { id: string; summary: string }> {
  const rows = db
    .prepare(
      `SELECT id, summary, json_extract(diff_json, '$.sourceTicketId') AS source_ticket_id
         FROM control_proposal
        WHERE status = 'pending'
          AND expires_at > ?
          AND json_extract(diff_json, '$.sourceTicketId') IS NOT NULL
        ORDER BY created_at DESC, rowid DESC`,
    )
    .all(nowMs) as unknown as { id: string; summary: string; source_ticket_id: string }[]
  const out = new Map<string, { id: string; summary: string }>()
  for (const r of rows) {
    if (!out.has(r.source_ticket_id)) {
      out.set(r.source_ticket_id, { id: r.id, summary: r.summary })
    }
  }
  return out
}

export function getLatestResolvedProposalForSourceTicket(
  db: Db,
  sourceTicketId: string,
): { id: string; status: string; summary: string; at: number } | undefined {
  const row = db
    .prepare(
      "SELECT id, status, summary, COALESCE(resolved_at, created_at) AS at FROM control_proposal WHERE status IN ('rejected', 'expired', 'stale') AND json_extract(diff_json, '$.sourceTicketId') = ? ORDER BY COALESCE(resolved_at, created_at) DESC, rowid DESC LIMIT 1",
    )
    .get(sourceTicketId) as { id: string; status: string; summary: string; at: number } | undefined
  return row ? { id: row.id, status: row.status, summary: row.summary, at: row.at } : undefined
}

export function listLatestResolvedProposalsBySourceTicket(
  db: Db,
): Map<string, { id: string; status: string; summary: string; at: number }> {
  const rows = db
    .prepare(
      `SELECT id, status, summary, COALESCE(resolved_at, created_at) AS at,
              json_extract(diff_json, '$.sourceTicketId') AS source_ticket_id
         FROM control_proposal
        WHERE status IN ('rejected', 'expired', 'stale')
          AND json_extract(diff_json, '$.sourceTicketId') IS NOT NULL
        ORDER BY COALESCE(resolved_at, created_at) DESC, rowid DESC`,
    )
    .all() as unknown as {
    id: string
    status: string
    summary: string
    at: number
    source_ticket_id: string
  }[]
  const out = new Map<string, { id: string; status: string; summary: string; at: number }>()
  for (const r of rows) {
    if (!out.has(r.source_ticket_id)) {
      out.set(r.source_ticket_id, { id: r.id, status: r.status, summary: r.summary, at: r.at })
    }
  }
  return out
}

export function listTicketBoardProposalsBySourceTicket(
  db: Db,
  now: number,
): {
  pending: Map<string, { id: string; summary: string }>
  resolved: Map<string, { id: string; status: string; summary: string; at: number }>
} {
  const rows = db
    .prepare(
      `SELECT id,
              status,
              summary,
              created_at,
              COALESCE(resolved_at, created_at) AS at,
              json_extract(diff_json, '$.sourceTicketId') AS source_ticket_id,
              rowid
         FROM control_proposal
        WHERE (
          (status = 'pending' AND expires_at > ?)
          OR status IN ('rejected', 'expired', 'stale')
        )
          AND json_extract(diff_json, '$.sourceTicketId') IS NOT NULL
        ORDER BY CASE WHEN status = 'pending' THEN created_at ELSE COALESCE(resolved_at, created_at) END DESC,
                 rowid DESC`,
    )
    .all(now) as unknown as {
    id: string
    status: string
    summary: string
    created_at: number
    at: number
    source_ticket_id: string
    rowid: number
  }[]
  const pending = new Map<string, { id: string; summary: string }>()
  const resolved = new Map<string, { id: string; status: string; summary: string; at: number }>()
  for (const r of rows) {
    if (r.status === 'pending') {
      if (!pending.has(r.source_ticket_id)) {
        pending.set(r.source_ticket_id, { id: r.id, summary: r.summary })
      }
    } else if (!resolved.has(r.source_ticket_id)) {
      resolved.set(r.source_ticket_id, {
        id: r.id,
        status: r.status,
        summary: r.summary,
        at: r.at,
      })
    }
  }
  return { pending, resolved }
}

export interface ProposalStatusSnapshot {
  status: ControlProposalStatus
  resolvedAt: number | null
  resolvedBy: string | null
  expiresAt: number
}

export function listProposalStatusSnapshotsByIds(
  db: Db,
  proposalIds: readonly string[],
): Map<string, ProposalStatusSnapshot> {
  const out = new Map<string, ProposalStatusSnapshot>()
  forEachStringIdChunk(proposalIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT id, status, resolved_at, resolved_by, expires_at FROM control_proposal WHERE id IN (${placeholders})`,
      )
      .all(...chunk) as unknown as {
      id: string
      status: ControlProposalStatus
      resolved_at: number | null
      resolved_by: string | null
      expires_at: number
    }[]
    for (const row of rows) {
      out.set(row.id, {
        status: row.status,
        resolvedAt: row.resolved_at,
        resolvedBy: row.resolved_by,
        expiresAt: row.expires_at,
      })
    }
  })
  return out
}

export function listProposalActorsByIds(
  db: Db,
  proposalIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(proposalIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, actor FROM control_proposal WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: string; actor: string | null }[]
    for (const row of rows) {
      if (row.actor !== null) out.set(row.id, row.actor)
    }
  })
  return out
}
