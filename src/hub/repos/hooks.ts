// Repository for lifecycle Hooks persistence (`plan_hook`, `plan_target`, `plan_hook_context`, `hook_run`).
// Strictly imports only `../store/db.ts` and `../../protocol/hooks.ts` (enforced by test/architecture.test.ts).
import type { Db } from '../store/db.ts'
import type {
  HookContextPayload,
  HookEvent,
  HookRunStatus,
  HookRunView,
  HookVisibility,
  PlanHookEntry,
  PlanTargetBaseline,
  PlanTargetKind,
  PlanTargetRecord,
} from '../../protocol/hooks.ts'

function parseJsonObject<T>(raw: string | null | undefined, fallback: T): T {
  if (!raw) return fallback
  try {
    return JSON.parse(raw) as T
  } catch {
    return fallback
  }
}

interface PlanHookDbRow {
  plan_id: number
  id: string
  kind: 'override' | 'custom'
  base_hook_id: string | null
  name: string | null
  enabled: number | null
  on_events_json: string | null
  priority: number | null
  command: string | null
  cwd: string | null
  timeout_ms: number | null
  visibility: HookVisibility | null
  vars_json: string | null
  source: 'user' | 'agent'
  approved: number
  created_at: number
  updated_at: number
}

function mapPlanHookRow(r: PlanHookDbRow): PlanHookEntry {
  const on = r.on_events_json ? parseJsonObject<HookEvent[]>(r.on_events_json, []) : undefined
  const vars = r.vars_json ? parseJsonObject<Record<string, string>>(r.vars_json, {}) : undefined
  return {
    id: r.id,
    planId: r.plan_id,
    kind: r.kind,
    ...(r.base_hook_id ? { baseHookId: r.base_hook_id } : {}),
    ...(r.name ? { name: r.name } : {}),
    ...(r.enabled !== null ? { enabled: r.enabled === 1 } : {}),
    ...(on?.length ? { on } : {}),
    ...(r.priority !== null ? { priority: r.priority } : {}),
    ...(r.command !== null ? { command: r.command } : {}),
    ...(r.cwd !== null ? { cwd: r.cwd } : {}),
    ...(r.timeout_ms !== null ? { timeoutMs: r.timeout_ms } : {}),
    ...(r.visibility ? { visibility: r.visibility } : {}),
    ...(vars && Object.keys(vars).length > 0 ? { vars } : {}),
    source: r.source,
    approved: r.approved === 1,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
  }
}

export function listPlanHooks(db: Db, planId: number): PlanHookEntry[] {
  const rows = db
    .prepare('SELECT * FROM plan_hook WHERE plan_id = ? ORDER BY created_at ASC, id ASC')
    .all(planId) as unknown as PlanHookDbRow[]
  return rows.map(mapPlanHookRow)
}

export function getPlanHook(db: Db, planId: number, id: string): PlanHookEntry | undefined {
  const row = db
    .prepare('SELECT * FROM plan_hook WHERE plan_id = ? AND id = ?')
    .get(planId, id) as unknown as PlanHookDbRow | undefined
  return row ? mapPlanHookRow(row) : undefined
}

export function upsertPlanHook(db: Db, entry: PlanHookEntry): void {
  db.prepare(
    `INSERT INTO plan_hook (
       plan_id, id, kind, base_hook_id, name, enabled, on_events_json, priority,
       command, cwd, timeout_ms, visibility, vars_json, source, approved, created_at, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (plan_id, id) DO UPDATE SET
       kind = excluded.kind,
       base_hook_id = excluded.base_hook_id,
       name = excluded.name,
       enabled = excluded.enabled,
       on_events_json = excluded.on_events_json,
       priority = excluded.priority,
       command = excluded.command,
       cwd = excluded.cwd,
       timeout_ms = excluded.timeout_ms,
       visibility = excluded.visibility,
       vars_json = excluded.vars_json,
       source = excluded.source,
       approved = excluded.approved,
       updated_at = excluded.updated_at`,
  ).run(
    entry.planId,
    entry.id,
    entry.kind,
    entry.baseHookId ?? null,
    entry.name ?? null,
    entry.enabled === undefined ? null : entry.enabled ? 1 : 0,
    entry.on ? JSON.stringify(entry.on) : null,
    entry.priority ?? null,
    entry.command ?? null,
    entry.cwd ?? null,
    entry.timeoutMs ?? null,
    entry.visibility ?? null,
    entry.vars ? JSON.stringify(entry.vars) : null,
    entry.source,
    entry.approved ? 1 : 0,
    entry.createdAt,
    entry.updatedAt,
  )
}

export function deletePlanHook(db: Db, planId: number, id: string): boolean {
  return (
    db.prepare('DELETE FROM plan_hook WHERE plan_id = ? AND id = ?').run(planId, id).changes > 0
  )
}

export function approvePlanHooksInTx(
  db: Db,
  planId: number,
  ids: readonly string[],
  now: number,
): number {
  if (ids.length === 0) return 0
  const placeholders = ids.map(() => '?').join(', ')
  return Number(
    db
      .prepare(
        `UPDATE plan_hook SET approved = 1, updated_at = ? WHERE plan_id = ? AND id IN (${placeholders})`,
      )
      .run(now, planId, ...ids).changes,
  )
}

interface PlanTargetDbRow {
  id: number
  plan_id: number
  target_key: string
  path: string
  kind: PlanTargetKind
  note: string | null
  baseline_json: string | null
  created_by: string
  created_at: number
  updated_at: number
}

function mapPlanTargetRow(r: PlanTargetDbRow): PlanTargetRecord {
  const baseline = r.baseline_json
    ? parseJsonObject<PlanTargetBaseline | undefined>(r.baseline_json, undefined)
    : undefined
  return {
    id: r.id,
    planId: r.plan_id,
    key: r.target_key,
    path: r.path,
    kind: r.kind,
    ...(r.note ? { note: r.note } : {}),
    ...(baseline ? { baseline } : {}),
    createdBy: r.created_by,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
  }
}

export function listPlanTargets(db: Db, planId: number): PlanTargetRecord[] {
  const rows = db
    .prepare('SELECT * FROM plan_target WHERE plan_id = ? ORDER BY id ASC')
    .all(planId) as unknown as PlanTargetDbRow[]
  return rows.map(mapPlanTargetRow)
}

export function upsertPlanTarget(
  db: Db,
  input: {
    planId: number
    key: string
    path: string
    kind: PlanTargetKind
    note?: string
    baseline?: PlanTargetBaseline
    createdBy: string
    now: number
  },
): PlanTargetRecord {
  db.prepare(
    `INSERT INTO plan_target (plan_id, target_key, path, kind, note, baseline_json, created_by, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (plan_id, target_key) DO UPDATE SET
       path = excluded.path,
       kind = excluded.kind,
       note = excluded.note,
       baseline_json = COALESCE(excluded.baseline_json, plan_target.baseline_json),
       updated_at = excluded.updated_at`,
  ).run(
    input.planId,
    input.key,
    input.path,
    input.kind,
    input.note ?? null,
    input.baseline ? JSON.stringify(input.baseline) : null,
    input.createdBy,
    input.now,
    input.now,
  )
  const row = db
    .prepare('SELECT * FROM plan_target WHERE plan_id = ? AND target_key = ?')
    .get(input.planId, input.key) as unknown as PlanTargetDbRow
  return mapPlanTargetRow(row)
}

export function deletePlanTarget(db: Db, planId: number, key: string): boolean {
  return (
    db.prepare('DELETE FROM plan_target WHERE plan_id = ? AND target_key = ?').run(planId, key)
      .changes > 0
  )
}

export function getPlanHookVars(db: Db, planId: number): Record<string, string> {
  const row = db
    .prepare('SELECT vars_json FROM plan_hook_context WHERE plan_id = ?')
    .get(planId) as { vars_json: string } | undefined
  return row ? parseJsonObject<Record<string, string>>(row.vars_json, {}) : {}
}

export function setPlanHookVars(
  db: Db,
  planId: number,
  vars: Record<string, string>,
  now: number,
): void {
  db.prepare(
    `INSERT INTO plan_hook_context (plan_id, vars_json, updated_at)
     VALUES (?, ?, ?)
     ON CONFLICT (plan_id) DO UPDATE SET vars_json = excluded.vars_json, updated_at = excluded.updated_at`,
  ).run(planId, JSON.stringify(vars), now)
}

interface HookRunDbRow {
  id: string
  hook_id: string
  hook_name: string
  source_scope: 'global' | 'project' | 'plan'
  event: HookEvent
  entity_type: 'plan'
  entity_id: string
  plan_id: number | null
  plan_slug: string | null
  project_id: string | null
  project_name: string | null
  command: string
  cwd: string
  timeout_ms: number
  visibility: HookVisibility
  status: HookRunStatus
  exit_code: number | null
  duration_ms: number | null
  summary: string | null
  error: string | null
  log_path: string | null
  context_path: string | null
  context_json: string | null
  artifacts_json: string | null
  triggered_by: string
  retry_of_run_id: string | null
  created_at: number
  started_at: number | null
  finished_at: number | null
}

type HookRunViewDbRow = Omit<HookRunDbRow, 'context_json'>

const HOOK_RUN_VIEW_COLUMNS = [
  'hr.id',
  'hr.hook_id',
  'hr.hook_name',
  'hr.source_scope',
  'hr.event',
  'hr.entity_type',
  'hr.entity_id',
  'hr.plan_id',
  'hr.plan_slug',
  'hr.project_id',
  'hr.project_name',
  'hr.command',
  'hr.cwd',
  'hr.timeout_ms',
  'hr.visibility',
  'hr.status',
  'hr.exit_code',
  'hr.duration_ms',
  'hr.summary',
  'hr.error',
  'hr.log_path',
  'hr.context_path',
  'hr.artifacts_json',
  'hr.triggered_by',
  'hr.retry_of_run_id',
  'hr.created_at',
  'hr.started_at',
  'hr.finished_at',
].join(', ')

export interface HookRunRecord extends HookRunView {
  cwd: string
  context?: HookContextPayload
}

function mapHookRunViewRow(r: HookRunViewDbRow): HookRunView {
  const artifacts = r.artifacts_json ? parseJsonObject<unknown[]>(r.artifacts_json, []) : undefined
  return {
    id: r.id,
    hookId: r.hook_id,
    hookName: r.hook_name,
    sourceScope: r.source_scope,
    event: r.event,
    entityType: r.entity_type,
    entityId: r.entity_id,
    ...(r.plan_id !== null ? { planId: r.plan_id } : {}),
    ...(r.plan_slug ? { planSlug: r.plan_slug } : {}),
    ...(r.project_id ? { projectId: r.project_id } : {}),
    ...(r.project_name ? { project: r.project_name } : {}),
    command: r.command,
    cwd: r.cwd,
    timeoutMs: r.timeout_ms,
    visibility: r.visibility,
    status: r.status,
    ...(r.exit_code !== null ? { exitCode: r.exit_code } : {}),
    ...(r.duration_ms !== null ? { durationMs: r.duration_ms } : {}),
    ...(r.summary ? { summary: r.summary } : {}),
    ...(r.error ? { error: r.error } : {}),
    ...(r.log_path ? { logPath: r.log_path } : {}),
    ...(r.context_path ? { contextPath: r.context_path } : {}),
    ...(artifacts?.length ? { artifacts } : {}),
    triggeredBy: r.triggered_by,
    ...(r.retry_of_run_id ? { retryOfRunId: r.retry_of_run_id } : {}),
    createdAt: r.created_at,
    ...(r.started_at !== null ? { startedAt: r.started_at } : {}),
    ...(r.finished_at !== null ? { finishedAt: r.finished_at } : {}),
  }
}

function mapHookRunRow(r: HookRunDbRow): HookRunRecord {
  const artifacts = r.artifacts_json ? parseJsonObject<unknown[]>(r.artifacts_json, []) : undefined
  const context = r.context_json
    ? parseJsonObject<HookContextPayload | undefined>(r.context_json, undefined)
    : undefined
  return {
    id: r.id,
    hookId: r.hook_id,
    hookName: r.hook_name,
    sourceScope: r.source_scope,
    event: r.event,
    entityType: r.entity_type,
    entityId: r.entity_id,
    ...(r.plan_id !== null ? { planId: r.plan_id } : {}),
    ...(r.plan_slug ? { planSlug: r.plan_slug } : {}),
    ...(r.project_id ? { projectId: r.project_id } : {}),
    ...(r.project_name ? { project: r.project_name } : {}),
    command: r.command,
    cwd: r.cwd,
    timeoutMs: r.timeout_ms,
    visibility: r.visibility,
    status: r.status,
    ...(r.exit_code !== null ? { exitCode: r.exit_code } : {}),
    ...(r.duration_ms !== null ? { durationMs: r.duration_ms } : {}),
    ...(r.summary ? { summary: r.summary } : {}),
    ...(r.error ? { error: r.error } : {}),
    ...(r.log_path ? { logPath: r.log_path } : {}),
    ...(r.context_path ? { contextPath: r.context_path } : {}),
    ...(artifacts?.length ? { artifacts } : {}),
    ...(context ? { context } : {}),
    triggeredBy: r.triggered_by,
    ...(r.retry_of_run_id ? { retryOfRunId: r.retry_of_run_id } : {}),
    createdAt: r.created_at,
    ...(r.started_at !== null ? { startedAt: r.started_at } : {}),
    ...(r.finished_at !== null ? { finishedAt: r.finished_at } : {}),
  }
}

export function stripHookRunRecord(rec: HookRunRecord): HookRunView {
  const { context: _context, ...view } = rec
  return view
}

export function insertHookRun(
  db: Db,
  input: {
    id: string
    hookId: string
    hookName: string
    sourceScope: 'global' | 'project' | 'plan'
    event: HookEvent
    entityType?: 'plan'
    entityId: string
    planId?: number | null
    planSlug?: string | null
    projectId?: string | null
    projectName?: string | null
    command: string
    cwd: string
    timeoutMs: number
    visibility: HookVisibility
    status: HookRunStatus
    summary?: string | null
    error?: string | null
    context?: HookContextPayload
    artifacts?: unknown[]
    triggeredBy: string
    retryOfRunId?: string | null
    createdAt: number
    finishedAt?: number | null
  },
): void {
  db.prepare(
    `INSERT INTO hook_run (
       id, hook_id, hook_name, source_scope, event, entity_type, entity_id,
       plan_id, plan_slug, project_id, project_name, command, cwd, timeout_ms,
       visibility, status, summary, error, context_json, artifacts_json,
       triggered_by, retry_of_run_id, created_at, finished_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    input.id,
    input.hookId,
    input.hookName,
    input.sourceScope,
    input.event,
    input.entityType ?? 'plan',
    input.entityId,
    input.planId ?? null,
    input.planSlug ?? null,
    input.projectId ?? null,
    input.projectName ?? null,
    input.command,
    input.cwd,
    input.timeoutMs,
    input.visibility,
    input.status,
    input.summary ?? null,
    input.error ?? null,
    input.context ? JSON.stringify(input.context) : null,
    input.artifacts ? JSON.stringify(input.artifacts) : null,
    input.triggeredBy,
    input.retryOfRunId ?? null,
    input.createdAt,
    input.finishedAt ?? null,
  )
}

export function getHookRunById(db: Db, id: string): HookRunRecord | undefined {
  const row = db.prepare('SELECT * FROM hook_run WHERE id = ?').get(id) as unknown as
    | HookRunDbRow
    | undefined
  return row ? mapHookRunRow(row) : undefined
}

export function getHookRunCwdById(db: Db, id: string): string | undefined {
  const row = db.prepare('SELECT cwd FROM hook_run WHERE id = ?').get(id) as unknown as
    | { cwd: string | null }
    | undefined
  return typeof row?.cwd === 'string' ? row.cwd : undefined
}

export function listHookRuns(
  db: Db,
  filter?: {
    planId?: number
    hookId?: string
    projectId?: string
    status?: HookRunStatus
    initiator?: string
    limit?: number
  },
): HookRunView[] {
  const clauses: string[] = []
  const params: (string | number)[] = []
  const join = filter?.initiator !== undefined ? 'INNER JOIN plan p ON p.id = hr.plan_id' : ''
  if (filter?.initiator !== undefined) {
    clauses.push('TRIM(p.initiator) = ?')
    params.push(filter.initiator.trim())
  }
  if (typeof filter?.planId === 'number') {
    clauses.push('hr.plan_id = ?')
    params.push(filter.planId)
  }
  if (filter?.hookId) {
    clauses.push('hr.hook_id = ?')
    params.push(filter.hookId)
  }
  if (filter?.projectId) {
    clauses.push('hr.project_id = ?')
    params.push(filter.projectId)
  }
  if (filter?.status) {
    clauses.push('hr.status = ?')
    params.push(filter.status)
  }
  const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : ''
  const limit = Math.min(200, Math.max(1, Math.floor(filter?.limit ?? 50)))
  params.push(limit)
  const rows = db
    .prepare(
      `SELECT ${HOOK_RUN_VIEW_COLUMNS} FROM hook_run hr ${join} ${where} ORDER BY hr.created_at DESC, hr.id DESC LIMIT ?`,
    )
    .all(...params) as unknown as HookRunViewDbRow[]
  return rows.map(mapHookRunViewRow)
}

export function markHookRunRunning(db: Db, id: string, startedAt: number): boolean {
  return (
    db
      .prepare(
        "UPDATE hook_run SET status = 'running', started_at = ? WHERE id = ? AND status = 'pending'",
      )
      .run(startedAt, id).changes > 0
  )
}

export function finishHookRun(
  db: Db,
  id: string,
  patch: {
    status: 'succeeded' | 'failed' | 'timed_out'
    exitCode?: number
    durationMs: number
    summary?: string
    error?: string
    logPath?: string
    contextPath?: string
    finishedAt: number
  },
): void {
  db.prepare(
    `UPDATE hook_run
        SET status = ?,
            exit_code = ?,
            duration_ms = ?,
            summary = ?,
            error = ?,
            log_path = ?,
            context_path = ?,
            finished_at = ?
      WHERE id = ?`,
  ).run(
    patch.status,
    patch.exitCode ?? null,
    patch.durationMs,
    patch.summary ?? null,
    patch.error ?? null,
    patch.logPath ?? null,
    patch.contextPath ?? null,
    patch.finishedAt,
    id,
  )
}
