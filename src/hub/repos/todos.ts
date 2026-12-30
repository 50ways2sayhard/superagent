// Ticket todos repository: canonical per-ticket user + agent checklist storage.
// Strictly follows hub/repos/ unidirectional dependency rules.
import { randomUUID } from 'node:crypto'
import type {
  TicketTodoItem,
  TicketTodoSource,
  TicketTodoStatus,
  TodoProgressItem,
} from '../../protocol/assignment.ts'
import type { Db } from '../store/db.ts'

export const MAX_TICKET_TODOS = 50
export const MAX_TICKET_TODO_CONTENT_LENGTH = 200

interface RawTicketTodoRow {
  id: string
  ticket_id: string
  content: string
  status: string
  source: string
  active_form: string | null
  user_checked: number
  sort_order: number
  created_at: number
  updated_at: number
}

function normalizeStatus(raw: unknown): TicketTodoStatus {
  if (raw === 'completed' || raw === 'in_progress' || raw === 'pending') return raw
  return 'pending'
}

function normalizeSource(raw: unknown): TicketTodoSource {
  return raw === 'agent' ? 'agent' : 'user'
}

export function normalizeTodoContent(raw: unknown): string {
  if (typeof raw !== 'string') return ''
  return raw.replace(/\s+/g, ' ').trim().slice(0, MAX_TICKET_TODO_CONTENT_LENGTH)
}

function todoKey(content: string): string {
  return normalizeTodoContent(content).toLowerCase()
}

function mapTodoRow(row: RawTicketTodoRow): TicketTodoItem {
  return {
    id: row.id,
    ticketId: row.ticket_id,
    content: row.content,
    status: normalizeStatus(row.status),
    source: normalizeSource(row.source),
    ...(row.active_form ? { activeForm: row.active_form } : {}),
    sortOrder: row.sort_order,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

function listRawTicketTodos(db: Db, ticketId: string): RawTicketTodoRow[] {
  return db
    .prepare(
      `SELECT id, ticket_id, content, status, source, active_form, user_checked, sort_order, created_at, updated_at
         FROM ticket_todo
        WHERE ticket_id = ?
        ORDER BY sort_order ASC, created_at ASC, id ASC`,
    )
    .all(ticketId) as unknown as RawTicketTodoRow[]
}

export function listTicketTodos(db: Db, ticketId: string): TicketTodoItem[] {
  return listRawTicketTodos(db, ticketId).map(mapTodoRow)
}

export function getTicketTodo(
  db: Db,
  ticketId: string,
  todoId: string,
): TicketTodoItem | undefined {
  const row = db
    .prepare(
      `SELECT id, ticket_id, content, status, source, active_form, user_checked, sort_order, created_at, updated_at
         FROM ticket_todo
        WHERE ticket_id = ? AND id = ?`,
    )
    .get(ticketId, todoId) as RawTicketTodoRow | undefined
  return row ? mapTodoRow(row) : undefined
}

export function countTicketTodos(db: Db, ticketId: string): { open: number; total: number } {
  const row = db
    .prepare(
      `SELECT COUNT(*) AS total,
              SUM(CASE WHEN status != 'completed' THEN 1 ELSE 0 END) AS open
         FROM ticket_todo
        WHERE ticket_id = ?`,
    )
    .get(ticketId) as { total: number; open: number | null } | undefined
  return {
    total: Number(row?.total ?? 0),
    open: Number(row?.open ?? 0),
  }
}

export function countOpenTicketTodos(db: Db, ticketId: string): number {
  return countTicketTodos(db, ticketId).open
}

export function countTodosByTicketIds(
  db: Db,
  ticketIds: readonly string[],
): Map<string, { open: number; total: number }> {
  const out = new Map<string, { open: number; total: number }>()
  if (ticketIds.length === 0) return out
  const placeholders = ticketIds.map(() => '?').join(', ')
  const rows = db
    .prepare(
      `SELECT ticket_id,
              COUNT(*) AS total,
              SUM(CASE WHEN status != 'completed' THEN 1 ELSE 0 END) AS open
         FROM ticket_todo
        WHERE ticket_id IN (${placeholders})
        GROUP BY ticket_id`,
    )
    .all(...ticketIds) as { ticket_id: string; total: number; open: number | null }[]
  for (const r of rows) {
    out.set(r.ticket_id, {
      total: Number(r.total ?? 0),
      open: Number(r.open ?? 0),
    })
  }
  return out
}

export function createTicketTodo(
  db: Db,
  input: {
    ticketId: string
    content: string
    status?: TicketTodoStatus
    source?: TicketTodoSource
    activeForm?: string
    now: number
  },
):
  | { ok: true; todo: TicketTodoItem }
  | { ok: false; code: 'INVALID_CONTENT' | 'TODO_LIMIT_EXCEEDED' } {
  const content = normalizeTodoContent(input.content)
  if (!content) return { ok: false, code: 'INVALID_CONTENT' }
  const existing = countTicketTodos(db, input.ticketId)
  if (existing.total >= MAX_TICKET_TODOS) {
    return { ok: false, code: 'TODO_LIMIT_EXCEEDED' }
  }
  const maxOrderRow = db
    .prepare(
      'SELECT COALESCE(MAX(sort_order), -1) AS max_order FROM ticket_todo WHERE ticket_id = ?',
    )
    .get(input.ticketId) as { max_order: number } | undefined
  const sortOrder = Number(maxOrderRow?.max_order ?? -1) + 1
  const id = `todo_${randomUUID().slice(0, 12)}`
  const status = normalizeStatus(input.status)
  const source = normalizeSource(input.source)
  const activeForm = input.activeForm ? normalizeTodoContent(input.activeForm) || null : null
  const userChecked = source === 'user' && status === 'completed' ? 1 : 0
  db.prepare(
    `INSERT INTO ticket_todo (
       id, ticket_id, content, status, source, active_form, user_checked, sort_order, created_at, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    id,
    input.ticketId,
    content,
    status,
    source,
    activeForm,
    userChecked,
    sortOrder,
    input.now,
    input.now,
  )
  return {
    ok: true,
    todo: {
      id,
      ticketId: input.ticketId,
      content,
      status,
      source,
      ...(activeForm ? { activeForm } : {}),
      sortOrder,
      createdAt: input.now,
      updatedAt: input.now,
    },
  }
}

export function updateTicketTodo(
  db: Db,
  input: {
    ticketId: string
    todoId: string
    content?: string
    status?: TicketTodoStatus
    userToggled?: boolean
    now: number
  },
): { ok: true; todo: TicketTodoItem } | { ok: false; code: 'NOT_FOUND' | 'INVALID_CONTENT' } {
  const row = db
    .prepare(
      `SELECT id, ticket_id, content, status, source, active_form, user_checked, sort_order, created_at, updated_at
         FROM ticket_todo
        WHERE ticket_id = ? AND id = ?`,
    )
    .get(input.ticketId, input.todoId) as RawTicketTodoRow | undefined
  if (!row) return { ok: false, code: 'NOT_FOUND' }

  let nextContent = row.content
  if (input.content !== undefined) {
    const cleaned = normalizeTodoContent(input.content)
    if (!cleaned) return { ok: false, code: 'INVALID_CONTENT' }
    nextContent = cleaned
  }
  const nextStatus =
    input.status !== undefined ? normalizeStatus(input.status) : normalizeStatus(row.status)
  const nextUserChecked =
    input.userToggled || (input.status !== undefined && input.status !== row.status)
      ? 1
      : row.user_checked
  const nextActiveForm = nextStatus === 'in_progress' ? row.active_form : null

  db.prepare(
    `UPDATE ticket_todo
        SET content = ?,
            status = ?,
            active_form = ?,
            user_checked = ?,
            updated_at = ?
      WHERE ticket_id = ? AND id = ?`,
  ).run(
    nextContent,
    nextStatus,
    nextActiveForm,
    nextUserChecked,
    input.now,
    input.ticketId,
    input.todoId,
  )

  return {
    ok: true,
    todo: {
      id: row.id,
      ticketId: row.ticket_id,
      content: nextContent,
      status: nextStatus,
      source: normalizeSource(row.source),
      ...(nextActiveForm ? { activeForm: nextActiveForm } : {}),
      sortOrder: row.sort_order,
      createdAt: row.created_at,
      updatedAt: input.now,
    },
  }
}

export function toggleTicketTodo(
  db: Db,
  input: {
    ticketId: string
    todoId: string
    completed?: boolean
    now: number
  },
): { ok: true; todo: TicketTodoItem } | { ok: false; code: 'NOT_FOUND' } {
  const existing = getTicketTodo(db, input.ticketId, input.todoId)
  if (!existing) return { ok: false, code: 'NOT_FOUND' }
  const nextCompleted =
    typeof input.completed === 'boolean' ? input.completed : existing.status !== 'completed'
  const res = updateTicketTodo(db, {
    ticketId: input.ticketId,
    todoId: input.todoId,
    status: nextCompleted ? 'completed' : 'pending',
    userToggled: true,
    now: input.now,
  })
  return res.ok ? res : { ok: false, code: 'NOT_FOUND' }
}

export function deleteTicketTodo(db: Db, ticketId: string, todoId: string): boolean {
  const res = db
    .prepare('DELETE FROM ticket_todo WHERE ticket_id = ? AND id = ?')
    .run(ticketId, todoId)
  return Number(res.changes ?? 0) > 0
}

export interface LiveTicketOpenTodosRow {
  ticketId: string
  placementRaw: string | null
  openCount: number
  workspaceDirs: string[]
}

export function listLiveTicketsWithOpenTodos(db: Db): LiveTicketOpenTodosRow[] {
  const rows = db
    .prepare(
      `SELECT t.id AS ticket_id,
              t.placement AS placement_raw,
              COUNT(td.id) AS open_count
         FROM ticket_todo td
         JOIN ticket t ON t.id = td.ticket_id
        WHERE t.ended IS NULL
          AND t.archived IS NULL
          AND td.status != 'completed'
        GROUP BY t.id`,
    )
    .all() as { ticket_id: string; placement_raw: string | null; open_count: number }[]
  if (rows.length === 0) return []
  const ids = rows.map((r) => r.ticket_id)
  const placeholders = ids.map(() => '?').join(', ')
  const cpRows = db
    .prepare(
      `SELECT DISTINCT ticket_id, workspace_dir
         FROM checkpoint
        WHERE ticket_id IN (${placeholders})`,
    )
    .all(...ids) as { ticket_id: string; workspace_dir: string }[]
  const dirsByTicket = new Map<string, string[]>()
  for (const cp of cpRows) {
    if (!cp.workspace_dir) continue
    const list = dirsByTicket.get(cp.ticket_id) ?? []
    list.push(cp.workspace_dir)
    dirsByTicket.set(cp.ticket_id, list)
  }
  return rows.map((r) => ({
    ticketId: r.ticket_id,
    placementRaw: r.placement_raw,
    openCount: Number(r.open_count ?? 0),
    workspaceDirs: dirsByTicket.get(r.ticket_id) ?? [],
  }))
}

/**
 * Reconciles an agent `TodoWrite` / `todo_list` snapshot into the canonical `ticket_todo` store
 * while preserving:
 * - all user-created items (`source === 'user'`), never removing them;
 * - all manual user checkoffs (`user_checked === 1`), never reverting or deleting them;
 * - the 50-item per-workspace cap.
 */
export function reconcileAgentTodos(
  db: Db,
  ticketId: string,
  incoming: readonly TodoProgressItem[],
  now: number,
): { items: TicketTodoItem[]; changed: boolean } {
  if (!incoming.length) {
    return { items: listTicketTodos(db, ticketId), changed: false }
  }

  // Deduplicate the full incoming snapshot by normalized content (last entry wins if duplicated)
  // before running stale-deletion, so existing agent items appearing past MAX_TICKET_TODOS are
  // never silently deleted. Only new insertions are capped at MAX_TICKET_TODOS.
  const normalizedIncoming: Array<{
    key: string
    content: string
    status: TicketTodoStatus
    activeForm: string | null
  }> = []
  const seenIncoming = new Map<string, number>()
  for (const raw of incoming) {
    const content = normalizeTodoContent(raw.content)
    if (!content) continue
    const key = todoKey(content)
    const status = normalizeStatus(raw.status)
    const activeForm =
      status === 'in_progress' && raw.activeForm
        ? normalizeTodoContent(raw.activeForm) || null
        : null
    const existingIdx = seenIncoming.get(key)
    if (existingIdx !== undefined) {
      normalizedIncoming[existingIdx] = { key, content, status, activeForm }
    } else {
      seenIncoming.set(key, normalizedIncoming.length)
      normalizedIncoming.push({ key, content, status, activeForm })
    }
  }
  if (normalizedIncoming.length === 0) {
    return { items: listTicketTodos(db, ticketId), changed: false }
  }

  const existingRows = listRawTicketTodos(db, ticketId)
  const existingByKey = new Map<string, RawTicketTodoRow>()
  for (const row of existingRows) {
    const k = todoKey(row.content)
    if (!existingByKey.has(k)) {
      existingByKey.set(k, row)
    }
  }

  let changed = false
  const updateStmt = db.prepare(
    `UPDATE ticket_todo
        SET content = ?,
            status = ?,
            active_form = ?,
            sort_order = ?,
            updated_at = ?
      WHERE id = ?`,
  )
  const insertStmt = db.prepare(
    `INSERT INTO ticket_todo (
       id, ticket_id, content, status, source, active_form, user_checked, sort_order, created_at, updated_at
     ) VALUES (?, ?, ?, ?, 'agent', ?, 0, ?, ?, ?)`,
  )
  const deleteStmt = db.prepare('DELETE FROM ticket_todo WHERE id = ?')

  // First, remove stale agent-owned items that were NOT manually toggled by the user
  // and are no longer present in the new agent snapshot.
  for (const row of existingRows) {
    const k = todoKey(row.content)
    if (!seenIncoming.has(k) && row.source === 'agent' && row.user_checked === 0) {
      deleteStmt.run(row.id)
      changed = true
    }
  }

  // Count remaining rows so we never exceed MAX_TICKET_TODOS when inserting new agent items.
  const keptRows = listRawTicketTodos(db, ticketId)
  let totalCount = keptRows.length
  let nextSortOrder = keptRows.reduce((max, r) => Math.max(max, r.sort_order), -1) + 1

  for (const item of normalizedIncoming) {
    const match = existingByKey.get(item.key)
    if (match) {
      // Preserve manual user checkoffs (`user_checked === 1`) and never uncheck a user-completed item.
      const preserveStatus =
        match.user_checked === 1 ||
        (match.source === 'user' && match.status === 'completed' && item.status !== 'completed')
      const nextStatus = preserveStatus ? normalizeStatus(match.status) : item.status
      const nextActiveForm = nextStatus === 'in_progress' ? item.activeForm : null
      // Preserve user-authored wording if source === 'user'.
      const nextContent = match.source === 'user' ? match.content : item.content
      if (
        nextContent !== match.content ||
        nextStatus !== match.status ||
        (nextActiveForm ?? null) !== (match.active_form ?? null)
      ) {
        updateStmt.run(nextContent, nextStatus, nextActiveForm, match.sort_order, now, match.id)
        changed = true
      }
    } else if (totalCount < MAX_TICKET_TODOS) {
      const id = `todo_${randomUUID().slice(0, 12)}`
      insertStmt.run(
        id,
        ticketId,
        item.content,
        item.status,
        item.activeForm,
        nextSortOrder++,
        now,
        now,
      )
      totalCount++
      changed = true
    }
  }

  return { items: listTicketTodos(db, ticketId), changed }
}
