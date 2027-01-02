import { extractConversationFtsFields } from '../../protocol/text.ts'
import type { Db } from '../store/db.ts'

const PLAN_TO_RE = /^plan:(\d+)$/

const conversationIndexColumnsCache = new WeakMap<Db, boolean>()

export function hasConversationIndexColumns(db: Db): boolean {
  const cached = conversationIndexColumnsCache.get(db)
  if (cached !== undefined) return cached
  const cols = new Set(
    (db.prepare('PRAGMA table_info(conversation)').all() as { name: string }[]).map((c) => c.name),
  )
  const hasAll =
    cols.has('target_to') && cols.has('speaker') && cols.has('ticket_id') && cols.has('trigger_id')
  conversationIndexColumnsCache.set(db, hasAll)
  return hasAll
}

export interface ConversationEntryInput {
  to?: string
  speaker?: string
  ticketId?: string
  triggerId?: string
}

function extractConversationIndexFields(entry: ConversationEntryInput): {
  targetTo: string
  speaker: string | null
  ticketId: string | null
  triggerId: string | null
} {
  const targetTo = entry.to?.trim() || 'main'
  const speaker = entry.speaker || null
  const ticketId = entry.ticketId || null
  const triggerId = entry.triggerId || null
  return { targetTo, speaker, ticketId, triggerId }
}

export function conversationToFilter(
  to?: string,
  tableAlias?: string,
  useMaterialized = true,
): { clause: string; params: (string | number)[] } {
  const target = to?.trim()
  if (!target) return { clause: '', params: [] }
  const prefix = tableAlias ? `${tableAlias}.` : ''
  if (!useMaterialized) {
    const bodyCol = `${prefix}body`
    if (target === 'main') {
      return {
        clause: `(json_extract(${bodyCol}, '$.to') IS NULL OR json_extract(${bodyCol}, '$.to') = 'main')`,
        params: [],
      }
    }
    const planMatch = PLAN_TO_RE.exec(target)
    if (planMatch) {
      const planId = Number(planMatch[1])
      if (Number.isInteger(planId) && planId > 0) {
        return {
          clause: `(json_extract(${bodyCol}, '$.to') = ? OR (json_extract(${bodyCol}, '$.speaker') = 'person' AND (json_extract(${bodyCol}, '$.ticketId') IN (SELECT id FROM ticket WHERE plan_id = ?) OR json_extract(${bodyCol}, '$.ticketId') = (SELECT planning_ticket_id FROM plan WHERE id = ?))))`,
          params: [target, planId, planId],
        }
      }
    }
    return { clause: `json_extract(${bodyCol}, '$.to') = ?`, params: [target] }
  }
  if (target === 'main') {
    return {
      clause: `${prefix}target_to = 'main'`,
      params: [],
    }
  }
  const planMatch = PLAN_TO_RE.exec(target)
  if (planMatch) {
    const planId = Number(planMatch[1])
    if (Number.isInteger(planId) && planId > 0) {
      return {
        clause: `(${prefix}target_to = ? OR (${prefix}speaker = 'person' AND ${prefix}ticket_id IN (SELECT id FROM ticket WHERE plan_id = ? UNION SELECT planning_ticket_id FROM plan WHERE id = ? AND planning_ticket_id IS NOT NULL)))`,
        params: [target, planId, planId],
      }
    }
  }
  return { clause: `${prefix}target_to = ?`, params: [target] }
}

export function hasRouterConversationMessage(db: Db, text: string): boolean {
  const speakerPred = hasConversationIndexColumns(db)
    ? "+speaker = 'router'"
    : "json_extract(body, '$.speaker') = 'router'"
  return !!db
    .prepare(
      `SELECT 1 FROM conversation WHERE ${speakerPred} AND json_extract(body, '$.text') = ? ORDER BY id DESC LIMIT 1`,
    )
    .get(text)
}

export function hasRouterConversationForTrigger(db: Db, triggerId: string): boolean {
  const sql = hasConversationIndexColumns(db)
    ? "SELECT 1 FROM conversation WHERE trigger_id = ? AND speaker = 'router' LIMIT 1"
    : "SELECT 1 FROM conversation WHERE json_extract(body, '$.speaker') = 'router' AND json_extract(body, '$.triggerId') = ? LIMIT 1"
  return !!db.prepare(sql).get(triggerId)
}

export function listRouterConversationRowsForTrigger(
  db: Db,
  triggerId: string,
  afterId: number,
): { id: number; body: string; at: number }[] {
  const sql = hasConversationIndexColumns(db)
    ? "SELECT id, json_remove(body, '$.images') AS body, at FROM conversation WHERE trigger_id = ? AND speaker = 'router' AND id > ? ORDER BY id ASC"
    : "SELECT id, json_remove(body, '$.images') AS body, at FROM conversation WHERE json_extract(body, '$.triggerId') = ? AND json_extract(body, '$.speaker') = 'router' AND id > ? ORDER BY id ASC"
  const rows = db.prepare(sql).all(triggerId, afterId) as unknown as {
    id: number
    body: string
    at: number
  }[]
  return rows.map((r) => ({ id: r.id, body: r.body, at: r.at }))
}

export function insertConversationEntry<T extends ConversationEntryInput>(
  db: Db,
  entry: T,
  at: number,
): number {
  const idx = extractConversationIndexFields(entry)
  const id = Number(
    db
      .prepare(
        'INSERT INTO conversation (body, at, target_to, speaker, ticket_id, trigger_id) VALUES (?, ?, ?, ?, ?, ?)',
      )
      .run(JSON.stringify(entry), at, idx.targetTo, idx.speaker, idx.ticketId, idx.triggerId)
      .lastInsertRowid,
  )
  const fields = extractConversationFtsFields(entry as unknown as Record<string, unknown>)
  db.prepare(
    'INSERT INTO conversation_fts (rowid, content, author, scope) VALUES (?, ?, ?, ?)',
  ).run(id, fields.content, fields.author, fields.scope)
  return id
}

export function listTicketConversationRows(
  db: Db,
  ticketId: string,
  opts?: { upToAt?: number },
): { id: number; body: Record<string, unknown>; at: number }[] {
  const useCols = hasConversationIndexColumns(db)
  const ticketPred = useCols ? 'ticket_id = ?' : "json_extract(body, '$.ticketId') = ?"
  const sql =
    opts?.upToAt !== undefined
      ? `SELECT id, body, at FROM conversation WHERE ${ticketPred} AND at <= ? ORDER BY id ASC`
      : `SELECT id, body, at FROM conversation WHERE ${ticketPred} ORDER BY id ASC`
  const rows = (opts?.upToAt !== undefined
    ? db.prepare(sql).all(ticketId, opts.upToAt)
    : db.prepare(sql).all(ticketId)) as unknown as { id: number; body: string; at: number }[]
  const out: { id: number; body: Record<string, unknown>; at: number }[] = []
  for (const r of rows) {
    try {
      const parsed = JSON.parse(r.body) as unknown
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        out.push({ id: r.id, body: parsed as Record<string, unknown>, at: r.at })
      }
    } catch {
      // Ignore malformed conversation JSON.
    }
  }
  return out
}

export function syncMissingConversationFts(db: Db): number {
  try {
    const convMax = (
      db.prepare('SELECT COALESCE(MAX(id), 0) AS n FROM conversation').get() as { n: number }
    ).n
    const ftsMax = (
      db.prepare('SELECT COALESCE(MAX(rowid), 0) AS n FROM conversation_fts').get() as { n: number }
    ).n
    if (convMax <= ftsMax) return 0
    const missing = db
      .prepare(
        'SELECT c.id, c.body FROM conversation c WHERE NOT EXISTS (SELECT 1 FROM conversation_fts f WHERE f.rowid = c.id)',
      )
      .all() as unknown as { id: number; body: string }[]
    if (missing.length === 0) return 0
    const ins = db.prepare(
      'INSERT INTO conversation_fts (rowid, content, author, scope) VALUES (?, ?, ?, ?)',
    )
    for (const row of missing) {
      const f = extractConversationFtsFields(row.body)
      ins.run(row.id, f.content, f.author, f.scope)
    }
    return missing.length
  } catch {
    return 0
  }
}

export interface ConversationFtsQuery {
  match: string
  scope?: string
  fromAt?: number
  toAt?: number
  speaker?: 'person' | 'role' | 'router'
  limit: number
  offset?: number
}

export interface ConversationFtsHitRow {
  id: number
  at: number
  body: string
  imageCount: number
  rank: number
}

export function searchConversationFts(
  db: Db,
  query: ConversationFtsQuery,
): ConversationFtsHitRow[] {
  syncMissingConversationFts(db)
  const useMaterialized = hasConversationIndexColumns(db)
  const clauses: string[] = ['conversation_fts MATCH ?']
  const params: (string | number)[] = [query.match]
  if (query.scope && query.scope !== 'all') {
    const filter = conversationToFilter(query.scope, 'c', useMaterialized)
    if (filter.clause) {
      clauses.push(filter.clause)
      params.push(...filter.params)
    }
  }
  if (typeof query.fromAt === 'number' && Number.isFinite(query.fromAt)) {
    clauses.push('c.at >= ?')
    params.push(query.fromAt)
  }
  if (typeof query.toAt === 'number' && Number.isFinite(query.toAt)) {
    clauses.push('c.at <= ?')
    params.push(query.toAt)
  }
  if (query.speaker) {
    clauses.push(useMaterialized ? 'c.speaker = ?' : "json_extract(c.body, '$.speaker') = ?")
    params.push(query.speaker)
  }
  const limit = Math.max(1, Math.min(200, Math.floor(query.limit)))
  const offset = Math.max(0, Math.floor(query.offset ?? 0))
  const rows = db
    .prepare(
      `SELECT c.id, c.at, json_remove(c.body, '$.images') AS body,
              CASE WHEN json_type(c.body, '$.images') = 'array' THEN json_array_length(json_extract(c.body, '$.images')) ELSE 0 END AS image_count,
              bm25(conversation_fts) AS rank
         FROM conversation_fts
         CROSS JOIN conversation c ON c.id = conversation_fts.rowid
        WHERE ${clauses.join(' AND ')}
        ORDER BY rank ASC, c.id DESC
        LIMIT ? OFFSET ?`,
    )
    .all(...params, limit, offset) as unknown as {
    id: number
    at: number
    body: string
    image_count: number
    rank: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    at: r.at,
    body: r.body,
    imageCount: r.image_count,
    rank: r.rank,
  }))
}

export interface ConversationWindowRow {
  id: number
  at: number
  body: string
  imageCount: number
}

export function conversationRowInScope(db: Db, id: number, scope: string): boolean {
  const filter = conversationToFilter(scope, undefined, hasConversationIndexColumns(db))
  if (!filter.clause) return !!db.prepare('SELECT 1 FROM conversation WHERE id = ? LIMIT 1').get(id)
  return !!db
    .prepare(`SELECT 1 FROM conversation WHERE id = ? AND ${filter.clause} LIMIT 1`)
    .get(id, ...filter.params)
}

export function listConversationWindowAroundId(
  db: Db,
  opts: { centerId: number; beforeCount: number; afterCount: number; scope?: string },
): {
  center?: ConversationWindowRow
  before: ConversationWindowRow[]
  after: ConversationWindowRow[]
} {
  const mapRow = (r: {
    id: number
    at: number
    body: string
    image_count: number
  }): ConversationWindowRow => ({
    id: r.id,
    at: r.at,
    body: r.body,
    imageCount: r.image_count,
  })
  const selectCols =
    "id, at, json_remove(body, '$.images') AS body, CASE WHEN json_type(body, '$.images') = 'array' THEN json_array_length(json_extract(body, '$.images')) ELSE 0 END AS image_count"
  const rawCenter = db
    .prepare(`SELECT ${selectCols} FROM conversation WHERE id = ? LIMIT 1`)
    .get(opts.centerId) as { id: number; at: number; body: string; image_count: number } | undefined
  if (!rawCenter) return { before: [], after: [] }

  const filter =
    opts.scope && opts.scope !== 'all'
      ? conversationToFilter(opts.scope, undefined, hasConversationIndexColumns(db))
      : { clause: '', params: [] }
  const andScope = filter.clause ? ` AND ${filter.clause}` : ''
  const beforeCount = Math.max(0, Math.min(20, Math.floor(opts.beforeCount)))
  const afterCount = Math.max(0, Math.min(20, Math.floor(opts.afterCount)))

  const before =
    beforeCount > 0
      ? (
          db
            .prepare(
              `SELECT ${selectCols} FROM conversation WHERE id < ?${andScope} ORDER BY id DESC LIMIT ?`,
            )
            .all(opts.centerId, ...filter.params, beforeCount) as unknown as {
            id: number
            at: number
            body: string
            image_count: number
          }[]
        )
          .reverse()
          .map(mapRow)
      : []

  const after =
    afterCount > 0
      ? (
          db
            .prepare(
              `SELECT ${selectCols} FROM conversation WHERE id > ?${andScope} ORDER BY id ASC LIMIT ?`,
            )
            .all(opts.centerId, ...filter.params, afterCount) as unknown as {
            id: number
            at: number
            body: string
            image_count: number
          }[]
        ).map(mapRow)
      : []

  return {
    center: mapRow(rawCenter),
    before,
    after,
  }
}

export function attachConversationTicketId(db: Db, triggerId: string, ticketId: string): void {
  db.prepare(
    "UPDATE conversation SET body = json_set(body, '$.ticketId', ?), ticket_id = ? WHERE trigger_id = ?",
  ).run(ticketId, ticketId, triggerId)
}

export function hasPersonConversationForTrigger(
  db: Db,
  triggerId: string,
  scope?: string,
): boolean {
  const useMaterialized = hasConversationIndexColumns(db)
  const filter = conversationToFilter(scope, undefined, useMaterialized)
  const baseWhere = useMaterialized
    ? "trigger_id = ? AND speaker = 'person'"
    : "json_extract(body, '$.triggerId') = ? AND json_extract(body, '$.speaker') = 'person'"
  const where = filter.clause ? `${baseWhere} AND ${filter.clause}` : baseWhere
  return !!db
    .prepare(`SELECT 1 FROM conversation WHERE ${where} LIMIT 1`)
    .get(triggerId, ...filter.params)
}

export function hasPersonConversationOutsideScope(
  db: Db,
  triggerId: string,
  targetScope: string,
): boolean {
  const sql = hasConversationIndexColumns(db)
    ? "SELECT 1 FROM conversation WHERE trigger_id = ? AND speaker = 'person' AND target_to != ? LIMIT 1"
    : "SELECT 1 FROM conversation WHERE json_extract(body, '$.triggerId') = ? AND json_extract(body, '$.speaker') = 'person' AND COALESCE(NULLIF(trim(json_extract(body, '$.to')), ''), 'main') != ? LIMIT 1"
  return !!db.prepare(sql).get(triggerId, targetScope)
}

export function countOlderConversationRows(db: Db, oldestId: number, to?: string): number {
  const filter = conversationToFilter(to, undefined, hasConversationIndexColumns(db))
  const where = filter.clause ? `id < ? AND ${filter.clause}` : 'id < ?'
  const row = db
    .prepare(`SELECT COUNT(*) AS n FROM conversation WHERE ${where}`)
    .get(oldestId, ...filter.params) as { n: number } | undefined
  return row?.n ?? 0
}

type RawConversationRow = { id: number; body: string; at: number; image_count?: number }

export interface ConversationPageRow {
  id: number
  body: string
  at: number
  imageCount?: number
}

function mapConversationRows(rows: RawConversationRow[]): ConversationPageRow[] {
  return rows.map((r) => ({
    id: r.id,
    body: r.body,
    at: r.at,
    ...(typeof r.image_count === 'number' && r.image_count > 0
      ? { imageCount: r.image_count }
      : {}),
  }))
}

const CONVERSATION_SELECT_NO_IMAGES =
  "id, json_remove(body, '$.images') AS body, at, CASE WHEN json_type(body, '$.images') = 'array' THEN json_array_length(json_extract(body, '$.images')) ELSE 0 END AS image_count"

export function queryConversationPageRows(
  db: Db,
  opts: { after?: number; before?: number; limit?: number; to?: string; excludeImages?: boolean },
): { rows: ConversationPageRow[]; hasMore: boolean; remainingOlder: number } {
  const cap = opts.limit
  const selectCols = opts.excludeImages ? CONVERSATION_SELECT_NO_IMAGES : 'id, body, at'
  const filter = conversationToFilter(opts.to, undefined, hasConversationIndexColumns(db))
  const andFilter = filter.clause ? ` AND ${filter.clause}` : ''

  if (opts.before !== undefined) {
    if (opts.before <= 1) return { rows: [], hasMore: false, remainingOlder: 0 }
    if (cap !== undefined) {
      const raw = db
        .prepare(
          `SELECT ${selectCols} FROM conversation WHERE id < ?${andFilter} ORDER BY id DESC LIMIT ?`,
        )
        .all(opts.before, ...filter.params, cap + 1) as unknown as RawConversationRow[]
      const hasMore = raw.length > cap
      const sliced = mapConversationRows(raw.slice(0, cap).reverse())
      const remainingOlder =
        hasMore && sliced.length > 0 ? countOlderConversationRows(db, sliced[0].id, opts.to) : 0
      return { rows: sliced, hasMore, remainingOlder }
    }
    const raw = db
      .prepare(`SELECT ${selectCols} FROM conversation WHERE id < ?${andFilter} ORDER BY id ASC`)
      .all(opts.before, ...filter.params) as unknown as RawConversationRow[]
    return { rows: mapConversationRows(raw), hasMore: false, remainingOlder: 0 }
  }

  const after = opts.after ?? 0
  if (cap !== undefined && after <= 0) {
    const raw = db
      .prepare(
        `SELECT ${selectCols} FROM conversation${filter.clause ? ` WHERE ${filter.clause}` : ''} ORDER BY id DESC LIMIT ?`,
      )
      .all(...filter.params, cap + 1) as unknown as RawConversationRow[]
    const hasMore = raw.length > cap
    const sliced = mapConversationRows(raw.slice(0, cap).reverse())
    const remainingOlder =
      hasMore && sliced.length > 0 ? countOlderConversationRows(db, sliced[0].id, opts.to) : 0
    return { rows: sliced, hasMore, remainingOlder }
  }

  if (cap !== undefined) {
    const raw = db
      .prepare(
        `SELECT ${selectCols} FROM conversation WHERE id > ?${andFilter} ORDER BY id ASC LIMIT ?`,
      )
      .all(after, ...filter.params, cap + 1) as unknown as RawConversationRow[]
    const hasMore = raw.length > cap
    return { rows: mapConversationRows(raw.slice(0, cap)), hasMore, remainingOlder: 0 }
  }

  const raw = db
    .prepare(`SELECT ${selectCols} FROM conversation WHERE id > ?${andFilter} ORDER BY id ASC`)
    .all(after, ...filter.params) as unknown as RawConversationRow[]
  return { rows: mapConversationRows(raw), hasMore: false, remainingOlder: 0 }
}

export interface ConversationOwnerScanRow {
  id: number
  at: number
  speaker: string | null
  author: string | null
  ticketId: string | null
  planId: number | null
  to: string | null
  triggerId: string | null
  planCardId: number | null
  planNoticeId: number | null
  planChangeId: number | null
  taskCardJson: string | null
  taskCardsJson: string | null
  proposalCardId: string | null
  proposalCardsJson: string | null
  questionCardId: string | null
  originTicketId: string | null
  originPlanId: number | null
}

type RawConversationOwnerScanRow = {
  id: number
  at: number
  speaker: string | null
  author: string | null
  ticket_id: string | null
  plan_id: number | null
  target_to: string | null
  trigger_id: string | null
  plan_card_id: number | null
  plan_notice_id: number | null
  plan_change_id: number | null
  task_card_json: string | null
  task_cards_json: string | null
  proposal_card_id: string | null
  proposal_cards_json: string | null
  question_card_id: string | null
  origin_ticket_id: string | null
  origin_plan_id: number | null
}

export function queryConversationOwnerScanBatch(
  db: Db,
  opts: {
    direction: 'asc' | 'desc'
    cursorId?: number
    to?: string
    limit: number
  },
): ConversationOwnerScanRow[] {
  const useMaterialized = hasConversationIndexColumns(db)
  const filter = conversationToFilter(opts.to, undefined, useMaterialized)
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (opts.cursorId !== undefined) {
    clauses.push(opts.direction === 'desc' ? 'id < ?' : 'id > ?')
    params.push(opts.cursorId)
  }
  if (filter.clause) {
    clauses.push(filter.clause)
    params.push(...filter.params)
  }
  const where = clauses.length ? ` WHERE ${clauses.join(' AND ')}` : ''
  const order = opts.direction === 'desc' ? 'ORDER BY id DESC' : 'ORDER BY id ASC'
  const speakerExpr = useMaterialized
    ? "COALESCE(speaker, json_extract(body, '$.speaker'))"
    : "json_extract(body, '$.speaker')"
  const ticketIdExpr = useMaterialized
    ? "COALESCE(ticket_id, json_extract(body, '$.ticketId'))"
    : "json_extract(body, '$.ticketId')"
  const targetToExpr = useMaterialized
    ? "COALESCE(target_to, json_extract(body, '$.to'))"
    : "json_extract(body, '$.to')"
  const triggerIdExpr = useMaterialized
    ? "COALESCE(trigger_id, json_extract(body, '$.triggerId'))"
    : "json_extract(body, '$.triggerId')"
  params.push(Math.max(1, Math.floor(opts.limit)))
  const raw = db
    .prepare(
      `SELECT id, at,
              ${speakerExpr} AS speaker,
              json_extract(body, '$.author') AS author,
              ${ticketIdExpr} AS ticket_id,
              json_extract(body, '$.planId') AS plan_id,
              ${targetToExpr} AS target_to,
              ${triggerIdExpr} AS trigger_id,
              json_extract(body, '$.planCard.planId') AS plan_card_id,
              json_extract(body, '$.planNotice.planId') AS plan_notice_id,
              json_extract(body, '$.planChangeReceipt.planId') AS plan_change_id,
              json_extract(body, '$.taskCard') AS task_card_json,
              json_extract(body, '$.taskCards') AS task_cards_json,
              json_extract(body, '$.proposalCard.proposalId') AS proposal_card_id,
              json_extract(body, '$.proposalCards') AS proposal_cards_json,
              json_extract(body, '$.questionCard.questionId') AS question_card_id,
              json_extract(body, '$.originMeta.ticketId') AS origin_ticket_id,
              json_extract(body, '$.originMeta.planId') AS origin_plan_id
         FROM conversation${where} ${order} LIMIT ?`,
    )
    .all(...params) as unknown as RawConversationOwnerScanRow[]
  return raw.map((r) => ({
    id: r.id,
    at: r.at,
    speaker: r.speaker,
    author: typeof r.author === 'string' ? r.author : null,
    ticketId: typeof r.ticket_id === 'string' ? r.ticket_id : null,
    planId: typeof r.plan_id === 'number' ? r.plan_id : null,
    to: typeof r.target_to === 'string' ? r.target_to : null,
    triggerId: typeof r.trigger_id === 'string' ? r.trigger_id : null,
    planCardId: typeof r.plan_card_id === 'number' ? r.plan_card_id : null,
    planNoticeId: typeof r.plan_notice_id === 'number' ? r.plan_notice_id : null,
    planChangeId: typeof r.plan_change_id === 'number' ? r.plan_change_id : null,
    taskCardJson: typeof r.task_card_json === 'string' ? r.task_card_json : null,
    taskCardsJson: typeof r.task_cards_json === 'string' ? r.task_cards_json : null,
    proposalCardId: typeof r.proposal_card_id === 'string' ? r.proposal_card_id : null,
    proposalCardsJson: typeof r.proposal_cards_json === 'string' ? r.proposal_cards_json : null,
    questionCardId: typeof r.question_card_id === 'string' ? r.question_card_id : null,
    originTicketId: typeof r.origin_ticket_id === 'string' ? r.origin_ticket_id : null,
    originPlanId: typeof r.origin_plan_id === 'number' ? r.origin_plan_id : null,
  }))
}

export function getConversationRowsByIds(
  db: Db,
  ids: readonly number[],
  opts?: { excludeImages?: boolean },
): ConversationPageRow[] {
  if (ids.length === 0) return []
  const selectCols = opts?.excludeImages ? CONVERSATION_SELECT_NO_IMAGES : 'id, body, at'
  const out: ConversationPageRow[] = []
  const chunkSize = 400
  for (let i = 0; i < ids.length; i += chunkSize) {
    const chunk = ids.slice(i, i + chunkSize)
    const placeholders = chunk.map(() => '?').join(',')
    const rows = db
      .prepare(
        `SELECT ${selectCols} FROM conversation WHERE id IN (${placeholders}) ORDER BY id ASC`,
      )
      .all(...chunk) as unknown as RawConversationRow[]
    for (const r of rows) {
      out.push({
        id: r.id,
        body: r.body,
        at: r.at,
        ...(typeof r.image_count === 'number' && r.image_count > 0
          ? { imageCount: r.image_count }
          : {}),
      })
    }
  }
  out.sort((a, b) => a.id - b.id)
  return out
}

export function getConversationRowById(
  db: Db,
  id: number,
): { id: number; body: string; at: number } | undefined {
  const row = db.prepare('SELECT id, body, at FROM conversation WHERE id = ?').get(id) as
    | RawConversationRow
    | undefined
  return row ? { id: row.id, body: row.body, at: row.at } : undefined
}

export function findLatestPersonConversationForTrigger(
  db: Db,
  triggerId: string,
): { id: number; body: string } | undefined {
  const where = hasConversationIndexColumns(db)
    ? "trigger_id = ? AND speaker = 'person'"
    : "json_extract(body, '$.speaker') = 'person' AND json_extract(body, '$.triggerId') = ?"
  const row = db
    .prepare(`SELECT id, body FROM conversation WHERE ${where} ORDER BY id DESC LIMIT 1`)
    .get(triggerId) as { id: number; body: string } | undefined
  return row ? { id: row.id, body: row.body } : undefined
}

export function insertCliMessage(db: Db, thread: string, body: string, at: number): void {
  db.prepare('INSERT INTO cli_message (thread, body, at) VALUES (?, ?, ?)').run(thread, body, at)
}

export function listCliMessagesAfter(
  db: Db,
  threads: string[],
  afterId: number,
  limit?: number,
): { id: number; body: string; at: number }[] {
  if (threads.length === 0) return []
  const placeholders = threads.map(() => '?').join(',')
  const hasLimit = typeof limit === 'number' && Number.isFinite(limit) && limit > 0
  const rows = (hasLimit
    ? db
        .prepare(
          `SELECT id, body, at FROM cli_message WHERE id > ? AND thread IN (${placeholders}) ORDER BY id LIMIT ?`,
        )
        .all(afterId, ...threads, Math.floor(limit))
    : db
        .prepare(
          `SELECT id, body, at FROM cli_message WHERE id > ? AND thread IN (${placeholders}) ORDER BY id`,
        )
        .all(afterId, ...threads)) as unknown as { id: number; body: string; at: number }[]
  return rows.map((r) => ({ id: r.id, body: r.body, at: r.at }))
}

export function listRecentConversationSummaries(
  db: Db,
  scope: string,
  limit: number,
): { id: number; at: number; body: string; imageCount: number }[] {
  const filter = conversationToFilter(scope, undefined, hasConversationIndexColumns(db))
  const where = filter.clause ? `WHERE ${filter.clause}` : ''
  const rows = db
    .prepare(
      `SELECT id, at, json_remove(body, '$.images') AS body,
        CASE WHEN json_type(body, '$.images') = 'array' THEN json_array_length(json_extract(body, '$.images')) ELSE 0 END AS image_count
       FROM conversation ${where} ORDER BY id DESC LIMIT ?`,
    )
    .all(...filter.params, limit) as unknown as {
    id: number
    at: number
    body: string
    image_count: number
  }[]
  return rows.map((r) => ({ id: r.id, at: r.at, body: r.body, imageCount: r.image_count }))
}

export function extractUserFacingConversationText(body: string): string {
  try {
    const entry = JSON.parse(body) as {
      text?: unknown
      taskCard?: { summary?: unknown }
      planNotice?: { summary?: unknown }
      questionCard?: { title?: unknown; questions?: { prompt?: unknown }[] }
    }
    if (entry.questionCard) {
      const parts: string[] = []
      if (typeof entry.questionCard.title === 'string' && entry.questionCard.title.trim()) {
        parts.push(entry.questionCard.title.trim())
      }
      if (Array.isArray(entry.questionCard.questions)) {
        for (const q of entry.questionCard.questions) {
          if (q && typeof q.prompt === 'string' && q.prompt.trim()) parts.push(q.prompt.trim())
        }
      }
      return parts.join('\n')
    }
    if (typeof entry.taskCard?.summary === 'string' && entry.taskCard.summary.trim()) {
      return entry.taskCard.summary.trim()
    }
    if (typeof entry.planNotice?.summary === 'string' && entry.planNotice.summary.trim()) {
      return entry.planNotice.summary.trim()
    }
    if (typeof entry.text === 'string' && entry.text.trim()) {
      return entry.text.trim()
    }
  } catch {
    // ignore malformed conversation body
  }
  return ''
}

export function listUserFacingMainConversationTextsSince(
  db: Db,
  afterId = 0,
): { lastId: number; texts: string[] } {
  const where = hasConversationIndexColumns(db)
    ? "target_to = 'main' AND id > ? AND speaker != 'person'"
    : "id > ? AND json_extract(body, '$.speaker') != 'person' AND (json_extract(body, '$.to') IS NULL OR json_extract(body, '$.to') = 'main')"
  const rows = db
    .prepare(
      `SELECT id, json_remove(body, '$.images') AS body FROM conversation WHERE ${where} ORDER BY id ASC`,
    )
    .all(afterId) as unknown as { id: number; body: string }[]
  let lastId = afterId
  const texts: string[] = []
  for (const row of rows) {
    if (row.id > lastId) lastId = row.id
    const extracted = extractUserFacingConversationText(row.body)
    if (extracted) texts.push(extracted)
  }
  return { lastId, texts }
}

export function listUserFacingMainConversationTexts(db: Db): string[] {
  return listUserFacingMainConversationTextsSince(db, 0).texts
}

export function getLatestConversationAt(db: Db): number {
  const row = db.prepare('SELECT COALESCE(MAX(at), 0) AS at FROM conversation').get() as
    | { at: number }
    | undefined
  return typeof row?.at === 'number' ? row.at : 0
}
