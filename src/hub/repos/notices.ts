// SQLite repository for `session_notice`.
import type { SessionTarget } from '../../domain/integration.ts'
import type { Db } from '../store/db.ts'

export type SessionNoticeStatus =
  | 'pending'
  | 'delivered'
  | 'handled'
  | 'ignored'
  | 'escalated'
  | 'failed'

export interface SessionNoticeRecord {
  id: string
  target: SessionTarget
  sourceKind: string
  sourceRef?: string
  sender: string
  topic: string
  title: string
  body: string
  meta: Record<string, unknown>
  dedupeKey?: string
  depth: number
  status: SessionNoticeStatus
  resolutionNote?: string
  createdAt: number
  settledAt?: number
}

interface RawNoticeRow {
  id: string
  target_kind: string
  target_id: string
  source_kind: string
  source_ref: string | null
  sender: string
  topic: string
  title: string
  body: string
  meta_json: string
  dedupe_key: string | null
  depth: number
  status: string
  resolution_note: string | null
  created_at: number
  settled_at: number | null
}

function rowToRecord(row: RawNoticeRow): SessionNoticeRecord {
  const target: SessionTarget =
    row.target_kind === 'plan'
      ? { kind: 'plan', planId: Number(row.target_id) }
      : row.target_kind === 'ticket'
        ? { kind: 'ticket', ticketId: row.target_id }
        : { kind: 'main' }
  let meta: Record<string, unknown> = {}
  try {
    const parsed = JSON.parse(row.meta_json)
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed))
      meta = parsed as Record<string, unknown>
  } catch {
    meta = {}
  }
  return {
    id: row.id,
    target,
    sourceKind: row.source_kind,
    ...(row.source_ref ? { sourceRef: row.source_ref } : {}),
    sender: row.sender,
    topic: row.topic,
    title: row.title,
    body: row.body,
    meta,
    ...(row.dedupe_key ? { dedupeKey: row.dedupe_key } : {}),
    depth: row.depth,
    status: row.status as SessionNoticeStatus,
    ...(row.resolution_note ? { resolutionNote: row.resolution_note } : {}),
    createdAt: row.created_at,
    ...(row.settled_at !== null ? { settledAt: row.settled_at } : {}),
  }
}

function targetParts(target: SessionTarget): { kind: string; id: string } {
  if (target.kind === 'plan') return { kind: 'plan', id: String(target.planId) }
  if (target.kind === 'ticket') return { kind: 'ticket', id: target.ticketId }
  return { kind: 'main', id: '' }
}

export function insertSessionNotice(db: Db, rec: Omit<SessionNoticeRecord, 'settledAt'>): void {
  const { kind, id } = targetParts(rec.target)
  db.prepare(
    `INSERT INTO session_notice (
      id, target_kind, target_id, source_kind, source_ref, sender, topic, title, body,
      meta_json, dedupe_key, depth, status, resolution_note, created_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    rec.id,
    kind,
    id,
    rec.sourceKind,
    rec.sourceRef ?? null,
    rec.sender,
    rec.topic,
    rec.title,
    rec.body,
    JSON.stringify(rec.meta ?? {}),
    rec.dedupeKey ?? null,
    rec.depth,
    rec.status,
    rec.resolutionNote ?? null,
    rec.createdAt,
  )
}

export function findNoticeByDedupe(
  db: Db,
  target: SessionTarget,
  dedupeKey: string,
): SessionNoticeRecord | null {
  const { kind, id } = targetParts(target)
  const row = db
    .prepare(
      'SELECT * FROM session_notice WHERE target_kind = ? AND target_id = ? AND dedupe_key = ? ORDER BY created_at DESC LIMIT 1',
    )
    .get(kind, id, dedupeKey) as RawNoticeRow | undefined
  return row ? rowToRecord(row) : null
}

export function getSessionNoticeById(db: Db, noticeId: string): SessionNoticeRecord | null {
  const row = db.prepare('SELECT * FROM session_notice WHERE id = ?').get(noticeId) as
    | RawNoticeRow
    | undefined
  return row ? rowToRecord(row) : null
}

export function listSessionNotices(
  db: Db,
  opts?: {
    targetKind?: 'main' | 'plan' | 'ticket'
    targetId?: string
    status?: SessionNoticeStatus
    limit?: number
  },
): SessionNoticeRecord[] {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (opts?.targetKind) {
    clauses.push('target_kind = ?')
    params.push(opts.targetKind)
  }
  if (opts?.targetId !== undefined) {
    clauses.push('target_id = ?')
    params.push(opts.targetId)
  }
  if (opts?.status) {
    clauses.push('status = ?')
    params.push(opts.status)
  }
  const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : ''
  const limit = Math.max(1, Math.min(200, opts?.limit ?? 50))
  params.push(limit)
  const rows = db
    .prepare(`SELECT * FROM session_notice ${where} ORDER BY created_at DESC LIMIT ?`)
    .all(...params) as unknown as RawNoticeRow[]
  return rows.map(rowToRecord)
}

export function updateSessionNoticeStatus(
  db: Db,
  noticeId: string,
  status: SessionNoticeStatus,
  opts?: { note?: string; settledAt?: number },
): boolean {
  const settledAt =
    status === 'handled' || status === 'ignored' || status === 'escalated' || status === 'failed'
      ? (opts?.settledAt ?? Date.now())
      : null
  const res = db
    .prepare(
      `UPDATE session_notice
       SET status = ?,
           resolution_note = COALESCE(?, resolution_note),
           settled_at = COALESCE(?, settled_at)
       WHERE id = ?`,
    )
    .run(status, opts?.note ?? null, settledAt, noticeId)
  return Number(res.changes ?? 0) > 0
}
