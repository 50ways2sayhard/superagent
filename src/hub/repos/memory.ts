import type { Db } from '../store/db.ts'
import { escapeLikePrefix, tableExists } from './kv.ts'

export type MemoryHorizon = 'short' | 'long'
export type MemoryScopeKind = 'global' | 'project' | 'role' | 'plan' | 'worker'
export type MemoryTrust = 'confirmed' | 'note'
export type MemoryStatus = 'active' | 'superseded' | 'archived' | 'promoted' | 'deleted'
export type MemorySourceKind = 'human' | 'question' | 'agent' | 'decision_log'

export interface MemoryPromotionProposal {
  targetScopeKind: Exclude<MemoryScopeKind, 'plan'>
  targetScopeId: string
  key: string
  abstract: string
  content?: string
  reason?: string
  proposedBy: string
  proposedAt: number
}

export interface MemoryRecord {
  id: number
  horizon: MemoryHorizon
  scopeKind: MemoryScopeKind
  scopeId: string
  trust: MemoryTrust
  key: string
  abstract: string
  content?: string
  hasContent?: boolean
  status: MemoryStatus
  sourceKind: MemorySourceKind
  sourceRef?: string
  promotedToId?: number
  promotionProposal?: MemoryPromotionProposal
  promotionDismissedAt?: number
  createdBy: string
  createdAt: number
  updatedAt: number
  expiresAt?: number
}

type RawMemoryRow = {
  id: number
  horizon: string
  scope_kind: string
  scope_id: string
  trust: string
  key: string
  abstract: string
  content?: string | null
  has_content?: number | boolean
  status: string
  source_kind: string
  source_ref: string | null
  promoted_to_id: number | null
  promotion_proposal_json: string | null
  promotion_dismissed_at: number | null
  created_by: string
  created_at: number
  updated_at: number
  expires_at: number | null
}

function parsePromotionProposal(raw: string | null): MemoryPromotionProposal | undefined {
  if (!raw) return undefined
  try {
    const parsed = JSON.parse(raw) as MemoryPromotionProposal | null
    if (!parsed || typeof parsed !== 'object') return undefined
    return parsed
  } catch {
    return undefined
  }
}

function mapMemoryRowWithOptions(row: RawMemoryRow, includeContent: boolean): MemoryRecord {
  const proposal = parsePromotionProposal(row.promotion_proposal_json)
  return {
    id: row.id,
    horizon: row.horizon as MemoryHorizon,
    scopeKind: row.scope_kind as MemoryScopeKind,
    scopeId: row.scope_id,
    trust: row.trust as MemoryTrust,
    key: row.key,
    abstract: row.abstract,
    ...(includeContent
      ? row.content !== null && row.content !== undefined && row.content !== ''
        ? { content: row.content }
        : {}
      : { hasContent: Boolean(row.has_content) }),
    status: row.status as MemoryStatus,
    sourceKind: row.source_kind as MemorySourceKind,
    ...(row.source_ref ? { sourceRef: row.source_ref } : {}),
    ...(typeof row.promoted_to_id === 'number' ? { promotedToId: row.promoted_to_id } : {}),
    ...(proposal ? { promotionProposal: proposal } : {}),
    ...(typeof row.promotion_dismissed_at === 'number'
      ? { promotionDismissedAt: row.promotion_dismissed_at }
      : {}),
    createdBy: row.created_by,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    ...(typeof row.expires_at === 'number' ? { expiresAt: row.expires_at } : {}),
  }
}

function mapMemoryRow(row: RawMemoryRow): MemoryRecord {
  return mapMemoryRowWithOptions(row, true)
}

export function insertMemoryRow(
  db: Db,
  input: {
    horizon: MemoryHorizon
    scopeKind: MemoryScopeKind
    scopeId: string
    trust: MemoryTrust
    key: string
    abstract: string
    content?: string
    status?: MemoryStatus
    sourceKind: MemorySourceKind
    sourceRef?: string
    promotedToId?: number
    promotionProposalJson?: string | null
    createdBy: string
    createdAt: number
    updatedAt: number
    expiresAt?: number
  },
): MemoryRecord {
  const status: MemoryStatus = input.status ?? 'active'
  const res = db
    .prepare(
      `INSERT INTO memory
         (horizon, scope_kind, scope_id, trust, key, abstract, content, status, source_kind, source_ref, promoted_to_id, promotion_proposal_json, created_by, created_at, updated_at, expires_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    )
    .run(
      input.horizon,
      input.scopeKind,
      input.scopeId,
      input.trust,
      input.key,
      input.abstract,
      input.content ?? null,
      status,
      input.sourceKind,
      input.sourceRef ?? null,
      typeof input.promotedToId === 'number' ? input.promotedToId : null,
      input.promotionProposalJson ?? null,
      input.createdBy,
      input.createdAt,
      input.updatedAt,
      typeof input.expiresAt === 'number' ? input.expiresAt : null,
    )
  const id = Number(res.lastInsertRowid)
  return getMemoryById(db, id)!
}

export function getMemoryById(db: Db, id: number): MemoryRecord | undefined {
  if (!tableExists(db, 'memory')) return undefined
  const row = db.prepare('SELECT * FROM memory WHERE id = ?').get(id) as RawMemoryRow | undefined
  return row ? mapMemoryRow(row) : undefined
}

export function findActiveMemoryByScopeKey(
  db: Db,
  scopeKind: MemoryScopeKind,
  scopeId: string,
  key: string,
): MemoryRecord | undefined {
  if (!tableExists(db, 'memory')) return undefined
  const row = db
    .prepare(
      "SELECT * FROM memory WHERE scope_kind = ? AND scope_id = ? AND key = ? AND status = 'active' ORDER BY updated_at DESC, id DESC LIMIT 1",
    )
    .get(scopeKind, scopeId, key) as RawMemoryRow | undefined
  return row ? mapMemoryRow(row) : undefined
}

export function countActiveMemoriesForScope(
  db: Db,
  scopeKind: MemoryScopeKind,
  scopeId: string,
): number {
  if (!tableExists(db, 'memory')) return 0
  const row = db
    .prepare(
      "SELECT COUNT(*) AS cnt FROM memory WHERE scope_kind = ? AND scope_id = ? AND status = 'active'",
    )
    .get(scopeKind, scopeId) as { cnt: number } | undefined
  return Number(row?.cnt ?? 0)
}

export function listMemoriesForScopes(
  db: Db,
  scopes: ReadonlyArray<{ scopeKind: MemoryScopeKind; scopeId: string }>,
  now: number,
): MemoryRecord[] {
  if (!tableExists(db, 'memory') || scopes.length === 0) return []
  const clauses: string[] = []
  const params: (string | number)[] = []
  for (const s of scopes) {
    clauses.push('(scope_kind = ? AND scope_id = ?)')
    params.push(s.scopeKind, s.scopeId)
  }
  const sql = `
    SELECT * FROM memory
    WHERE status = 'active'
      AND (expires_at IS NULL OR expires_at > ?)
      AND (${clauses.join(' OR ')})
    ORDER BY updated_at DESC, id DESC
  `
  const rows = db.prepare(sql).all(now, ...params) as unknown as RawMemoryRow[]
  return rows.map(mapMemoryRow)
}

export function listMemoryRecords(
  db: Db,
  filter?: {
    scopeKind?: MemoryScopeKind
    scopeId?: string
    horizon?: MemoryHorizon
    trust?: MemoryTrust
    status?: MemoryStatus
    keyPrefix?: string
    query?: string
    pendingPromotionOnly?: boolean
    includeArchived?: boolean
    includeContent?: boolean
    ownerLogin?: string
    limit?: number
  },
): MemoryRecord[] {
  if (!tableExists(db, 'memory')) return []
  const where: string[] = []
  const params: (string | number)[] = []
  if (filter?.status) {
    where.push('status = ?')
    params.push(filter.status)
  } else if (filter?.pendingPromotionOnly) {
    where.push("status IN ('active', 'archived') AND promotion_proposal_json IS NOT NULL")
  } else if (filter?.includeArchived) {
    where.push("status IN ('active', 'archived', 'promoted')")
  } else {
    where.push("status = 'active'")
  }
  if (filter?.scopeKind) {
    where.push('scope_kind = ?')
    params.push(filter.scopeKind)
  }
  if (filter?.scopeId !== undefined) {
    where.push('scope_id = ?')
    params.push(filter.scopeId)
  }
  if (filter?.horizon) {
    where.push('horizon = ?')
    params.push(filter.horizon)
  }
  if (filter?.trust) {
    where.push('trust = ?')
    params.push(filter.trust)
  }
  if (filter?.keyPrefix) {
    where.push("key LIKE ? ESCAPE '\\'")
    params.push(escapeLikePrefix(filter.keyPrefix))
  }
  if (filter?.query && filter.query.trim()) {
    const q = `%${filter.query.trim().toLowerCase()}%`
    where.push(
      "(lower(key) LIKE ? OR lower(abstract) LIKE ? OR lower(COALESCE(content, '')) LIKE ?)",
    )
    params.push(q, q, q)
  }
  if (filter?.ownerLogin !== undefined) {
    const owner = filter.ownerLogin.trim()
    if (!owner) return []
    if (tableExists(db, 'plan')) {
      where.push(
        `((scope_kind = 'plan' AND EXISTS (
          SELECT 1 FROM plan p
          WHERE p.id = CAST(
              CASE
                WHEN SUBSTR(TRIM(memory.scope_id), 1, 5) = 'plan:' THEN SUBSTR(TRIM(memory.scope_id), 6)
                ELSE TRIM(memory.scope_id)
              END AS INTEGER
            )
            AND (CAST(p.id AS TEXT) = TRIM(memory.scope_id) OR ('plan:' || CAST(p.id AS TEXT)) = TRIM(memory.scope_id))
            AND TRIM(COALESCE(p.initiator, '')) = ?
        )) OR (scope_kind != 'plan' AND TRIM(created_by) = ?))`,
      )
      params.push(owner, owner)
    } else {
      where.push("(scope_kind != 'plan' AND TRIM(created_by) = ?)")
      params.push(owner)
    }
  }
  const limit = Math.max(1, Math.min(500, Math.floor(filter?.limit ?? 200)))
  const includeContent = filter?.includeContent !== false
  const projection = includeContent
    ? '*'
    : `id, horizon, scope_kind, scope_id, trust, key, abstract,
      (content IS NOT NULL AND TRIM(content) != '') AS has_content,
      status, source_kind, source_ref, promoted_to_id,
      promotion_proposal_json, promotion_dismissed_at,
      created_by, created_at, updated_at, expires_at`
  const sql = `SELECT ${projection} FROM memory ${where.length ? `WHERE ${where.join(' AND ')}` : ''} ORDER BY updated_at DESC, id DESC LIMIT ?`
  const rows = db.prepare(sql).all(...params, limit) as unknown as RawMemoryRow[]
  return rows.map((row) => mapMemoryRowWithOptions(row, includeContent))
}

export function updateMemoryRow(
  db: Db,
  id: number,
  patch: {
    horizon: MemoryHorizon
    scopeKind: MemoryScopeKind
    scopeId: string
    trust: MemoryTrust
    key: string
    abstract: string
    content: string | null
    updatedAt: number
    expiresAt: number | null
  },
): void {
  db.prepare(
    `UPDATE memory
     SET horizon = ?, scope_kind = ?, scope_id = ?, trust = ?, key = ?, abstract = ?, content = ?, updated_at = ?, expires_at = ?
     WHERE id = ?`,
  ).run(
    patch.horizon,
    patch.scopeKind,
    patch.scopeId,
    patch.trust,
    patch.key,
    patch.abstract,
    patch.content,
    patch.updatedAt,
    patch.expiresAt,
    id,
  )
}

export function markMemoryStatus(
  db: Db,
  id: number,
  status: MemoryStatus,
  updatedAt: number,
  extra?: { promotedToId?: number | null; clearPromotionProposal?: boolean },
): void {
  const sets = ['status = ?', 'updated_at = ?']
  const params: (string | number | null)[] = [status, updatedAt]
  if (extra?.promotedToId !== undefined) {
    sets.push('promoted_to_id = ?')
    params.push(extra.promotedToId)
  }
  if (extra?.clearPromotionProposal) {
    sets.push('promotion_proposal_json = NULL')
  }
  params.push(id)
  db.prepare(`UPDATE memory SET ${sets.join(', ')} WHERE id = ?`).run(...params)
}

export function setMemoryPromotionProposal(
  db: Db,
  id: number,
  proposalJson: string | null,
  updatedAt: number,
): void {
  db.prepare('UPDATE memory SET promotion_proposal_json = ?, updated_at = ? WHERE id = ?').run(
    proposalJson,
    updatedAt,
    id,
  )
}

export function markMemoryPromotionDismissed(db: Db, id: number, now: number): void {
  db.prepare(
    'UPDATE memory SET promotion_proposal_json = NULL, promotion_dismissed_at = ?, updated_at = ? WHERE id = ?',
  ).run(now, now, id)
}

export function archiveActiveMemoriesForPlan(db: Db, planId: number, now: number): number[] {
  if (!tableExists(db, 'memory')) return []
  const rows = db
    .prepare(
      "SELECT id FROM memory WHERE scope_kind = 'plan' AND scope_id = ? AND status = 'active'",
    )
    .all(String(planId)) as unknown as { id: number }[]
  if (!rows.length) return []
  db.prepare(
    "UPDATE memory SET status = 'archived', updated_at = ? WHERE scope_kind = 'plan' AND scope_id = ? AND status = 'active'",
  ).run(now, String(planId))
  return rows.map((r) => r.id)
}

export function findEffectiveDeletedTombstone(
  db: Db,
  scopeKind: MemoryScopeKind,
  scopeId: string,
  key: string,
): MemoryRecord | undefined {
  if (!tableExists(db, 'memory')) return undefined
  const deleted = db
    .prepare(
      "SELECT * FROM memory WHERE scope_kind = ? AND scope_id = ? AND key = ? AND status = 'deleted' ORDER BY updated_at DESC, id DESC LIMIT 1",
    )
    .get(scopeKind, scopeId, key) as RawMemoryRow | undefined
  if (!deleted) return undefined
  const resurrected = db
    .prepare(
      `SELECT 1 FROM memory
        WHERE scope_kind = ? AND scope_id = ? AND key = ?
          AND status = 'active' AND trust = 'confirmed'
          AND (updated_at > ? OR (updated_at = ? AND id > ?))
        LIMIT 1`,
    )
    .get(scopeKind, scopeId, key, deleted.updated_at, deleted.updated_at, deleted.id)
  return resurrected ? undefined : mapMemoryRow(deleted)
}

export function listActiveNoteMemories(db: Db, limit = 200): MemoryRecord[] {
  if (!tableExists(db, 'memory')) return []
  const rows = db
    .prepare(
      "SELECT * FROM memory WHERE status = 'active' AND trust = 'note' ORDER BY updated_at DESC, id DESC LIMIT ?",
    )
    .all(Math.max(1, Math.min(500, Math.floor(limit)))) as unknown as RawMemoryRow[]
  return rows.map(mapMemoryRow)
}

export function listActiveConfirmedMemories(db: Db, limit = 500): MemoryRecord[] {
  if (!tableExists(db, 'memory')) return []
  const rows = db
    .prepare(
      "SELECT * FROM memory WHERE status = 'active' AND trust = 'confirmed' ORDER BY updated_at DESC, id DESC LIMIT ?",
    )
    .all(Math.max(1, Math.min(1000, Math.floor(limit)))) as unknown as RawMemoryRow[]
  return rows.map(mapMemoryRow)
}

export function listExpiredOrStaleShortMemories(
  db: Db,
  opts: { now: number; staleBeforeAt?: number; limit?: number },
): MemoryRecord[] {
  if (!tableExists(db, 'memory')) return []
  const limit = Math.max(1, Math.min(500, Math.floor(opts.limit ?? 200)))
  if (typeof opts.staleBeforeAt === 'number' && Number.isFinite(opts.staleBeforeAt)) {
    const rows = db
      .prepare(
        `SELECT * FROM memory
          WHERE status = 'active'
            AND (
              (expires_at IS NOT NULL AND expires_at <= ?)
              OR (horizon = 'short' AND updated_at <= ? AND promotion_proposal_json IS NULL)
            )
          ORDER BY updated_at ASC, id ASC
          LIMIT ?`,
      )
      .all(opts.now, opts.staleBeforeAt, limit) as unknown as RawMemoryRow[]
    return rows.map(mapMemoryRow)
  }
  const rows = db
    .prepare(
      `SELECT * FROM memory
        WHERE status = 'active'
          AND expires_at IS NOT NULL AND expires_at <= ?
        ORDER BY updated_at ASC, id ASC
        LIMIT ?`,
    )
    .all(opts.now, limit) as unknown as RawMemoryRow[]
  return rows.map(mapMemoryRow)
}
