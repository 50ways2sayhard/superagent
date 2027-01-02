import type { Db } from '../store/db.ts'
import { cleanGitDiffTargets, type GitDiffTarget } from '../../protocol/git-diff.ts'
import { tableExists } from './kv.ts'
import { forEachPositiveIntIdChunk, parseExtractedDiffTargetRows } from './sql.ts'

export function getPlanOwner(
  db: Db,
  planId: number,
): { id: number; initiator: string } | undefined {
  if (!tableExists(db, 'plan')) return undefined
  const row = db.prepare('SELECT id, initiator FROM plan WHERE id = ?').get(planId) as
    | { id: number; initiator: string }
    | undefined
  return row ? { id: row.id, initiator: row.initiator } : undefined
}

export function listPlanInitiatorsByIds(db: Db, planIds: readonly number[]): Map<number, string> {
  const out = new Map<number, string>()
  let hasPlanTable: boolean | undefined
  forEachPositiveIntIdChunk(planIds, (chunk, placeholders) => {
    if (hasPlanTable === undefined) {
      hasPlanTable = tableExists(db, 'plan')
    }
    if (!hasPlanTable) return
    const rows = db
      .prepare(`SELECT id, initiator FROM plan WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: number; initiator: string }[]
    for (const r of rows) {
      out.set(r.id, r.initiator)
    }
  })
  return out
}

export interface ActivePlanBriefRow {
  id: number
  slug: string
  statusCode: number
  projectName?: string
  updatedAt: number
}

type RawPlanBriefRow = {
  id: number
  slug: string
  status: number
  project_name: string | null
  updated_at: number
}

function mapActivePlanBriefRow(r: RawPlanBriefRow): ActivePlanBriefRow {
  return {
    id: r.id,
    slug: r.slug,
    statusCode: r.status,
    ...(r.project_name ? { projectName: r.project_name } : {}),
    updatedAt: r.updated_at,
  }
}

export function getActivePlanBriefRow(
  db: Db,
  planId: number,
  initiator?: string,
): ActivePlanBriefRow | undefined {
  if (!tableExists(db, 'plan')) return undefined
  const row = initiator
    ? (db
        .prepare(
          'SELECT id, slug, status, project_name, updated_at FROM plan WHERE id = ? AND status != 6 AND initiator = ?',
        )
        .get(planId, initiator) as RawPlanBriefRow | undefined)
    : (db
        .prepare(
          'SELECT id, slug, status, project_name, updated_at FROM plan WHERE id = ? AND status != 6',
        )
        .get(planId) as RawPlanBriefRow | undefined)
  return row ? mapActivePlanBriefRow(row) : undefined
}

export function listActivePlanBriefRows(db: Db, initiator?: string): ActivePlanBriefRow[] {
  if (!tableExists(db, 'plan')) return []
  const rows = initiator
    ? (db
        .prepare(
          'SELECT id, slug, status, project_name, updated_at FROM plan WHERE status != 6 AND initiator = ? ORDER BY updated_at DESC, id DESC',
        )
        .all(initiator) as unknown as RawPlanBriefRow[])
    : (db
        .prepare(
          'SELECT id, slug, status, project_name, updated_at FROM plan WHERE status != 6 ORDER BY updated_at DESC, id DESC',
        )
        .all() as unknown as RawPlanBriefRow[])
  return rows.map(mapActivePlanBriefRow)
}

export function listPlanIdAndSlugs(db: Db): { id: number; slug: string }[] {
  const rows = db.prepare('SELECT id, slug FROM plan').all() as unknown as {
    id: number
    slug: string
  }[]
  return rows.map((r) => ({ id: r.id, slug: r.slug }))
}

export function getPlanProjectRef(
  db: Db,
  planId: number,
): { projectId: string | null; projectName: string | null } | undefined {
  const row = db.prepare('SELECT project_id, project_name FROM plan WHERE id = ?').get(planId) as
    | { project_id: string | null; project_name: string | null }
    | undefined
  return row ? { projectId: row.project_id, projectName: row.project_name } : undefined
}

export function getPlanSlug(db: Db, planId: number): string | undefined {
  const row = db.prepare('SELECT slug FROM plan WHERE id = ?').get(planId) as
    | { slug: string }
    | undefined
  return row?.slug
}

export function listPlanSlugsByIds(db: Db, planIds: readonly number[]): Map<number, string> {
  const out = new Map<number, string>()
  forEachPositiveIntIdChunk(planIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, slug FROM plan WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: number; slug: string }[]
    for (const r of rows) {
      out.set(r.id, r.slug)
    }
  })
  return out
}

export function getPlanSessionRef(
  db: Db,
  planId: number,
): { id: number; sessionId: string | null; initiator: string } | undefined {
  const row = db.prepare('SELECT id, session_id, initiator FROM plan WHERE id = ?').get(planId) as
    | { id: number; session_id: string | null; initiator: string }
    | undefined
  return row ? { id: row.id, sessionId: row.session_id, initiator: row.initiator } : undefined
}

export function getPlanStepSummary(
  db: Db,
  stepId: number,
): { stepKey: string; title: string } | undefined {
  const row = db.prepare('SELECT step_key, title FROM plan_step WHERE id = ?').get(stepId) as
    | { step_key: string; title: string }
    | undefined
  return row ? { stepKey: row.step_key, title: row.title } : undefined
}

export function listPlanStepSummariesByIds(
  db: Db,
  stepIds: readonly number[],
): Map<number, { stepKey: string; title: string }> {
  const out = new Map<number, { stepKey: string; title: string }>()
  forEachPositiveIntIdChunk(stepIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, step_key, title FROM plan_step WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: number; step_key: string; title: string }[]
    for (const r of rows) {
      out.set(r.id, { stepKey: r.step_key, title: r.title })
    }
  })
  return out
}

export function findPlanIdByPlanningTicket(db: Db, ticketId: string): number | undefined {
  const row = db
    .prepare('SELECT id FROM plan WHERE planning_ticket_id = ? ORDER BY id DESC LIMIT 1')
    .get(ticketId) as { id: number } | undefined
  return typeof row?.id === 'number' && row.id > 0 ? row.id : undefined
}

export interface PlanCardHydrationSnapshot {
  slug: string
  title: string
  summary: string
  statusCode: number
  projectId: string | null
  projectName: string | null
  planningTicketId: string | null
  pendingReapprovalReason: string | null
  version: number
  stepCount: number
}

export function listPlanCardHydrationSnapshotsByIds(
  db: Db,
  planIds: readonly number[],
): Map<number, PlanCardHydrationSnapshot> {
  const out = new Map<number, PlanCardHydrationSnapshot>()
  forEachPositiveIntIdChunk(planIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT p.id, p.slug, p.title, p.summary, p.status, p.project_id, p.project_name,
                p.planning_ticket_id, p.pending_reapproval_reason, p.version,
                COALESCE(ps.step_count, 0) AS step_count
           FROM plan p
           LEFT JOIN (
             SELECT plan_id, COUNT(*) AS step_count
               FROM plan_step
              WHERE plan_id IN (${placeholders})
              GROUP BY plan_id
           ) ps ON ps.plan_id = p.id
          WHERE p.id IN (${placeholders})`,
      )
      .all(...chunk, ...chunk) as unknown as {
      id: number
      slug: string
      title: string
      summary: string
      status: number
      project_id: string | null
      project_name: string | null
      planning_ticket_id: string | null
      pending_reapproval_reason: string | null
      version: number
      step_count: number
    }[]
    for (const row of rows) {
      out.set(row.id, {
        slug: row.slug,
        title: row.title,
        summary: row.summary,
        statusCode: row.status,
        projectId: row.project_id,
        projectName: row.project_name,
        planningTicketId: row.planning_ticket_id,
        pendingReapprovalReason: row.pending_reapproval_reason,
        version: row.version,
        stepCount: row.step_count,
      })
    }
  })
  return out
}

export interface PlanRecord {
  id: number
  sessionId: string | null
  slug: string
  title: string
  summary: string
  bodyMarkdown: string
  status: number
  projectId: string | null
  projectName: string | null
  authorRole: string | null
  orchestratorRoleId: string | null
  orchestratorRole: string | null
  pendingReapprovalReason: string | null
  planningTicketId: string | null
  initiator: string
  version: number
  syncToProjectFile: boolean
  completionSummary: string | null
  completedAt: number | null
  createdAt: number
  updatedAt: number
  archivedAt: number | null
}

export interface PlanSummaryRow {
  id: number
  sessionId: string | null
  slug: string
  title: string
  summary: string
  hasBodyMarkdown: boolean
  status: number
  projectId: string | null
  projectName: string | null
  authorRole: string | null
  orchestratorRoleId: string | null
  orchestratorRole: string | null
  pendingReapprovalReason: string | null
  planningTicketId: string | null
  initiator: string
  version: number
  syncToProjectFile: boolean
  hasCompletionSummary: boolean
  createdAt: number
  updatedAt: number
  archivedAt: number | null
}

export interface PlanArtifactCountRow {
  planId: number
  sourceReportId: number | null
  pr: string | null
}

export interface PlanStepRecord {
  id: number
  planId: number
  stepKey: string
  sortOrder: number
  title: string
  description: string
  role: string | null
  ticketId: string | null
}

export interface PlanStepWriteInput {
  stepKey: string
  title: string
  description: string
  role?: string
  dependsOn: string[]
}

export interface PlanActivityRecord {
  id: number
  planId: number
  turnId: string
  kind: string
  text: string
  at: number
}

type RawFullPlanRow = {
  id: number
  session_id: string | null
  slug: string
  title: string
  summary: string
  body_markdown: string
  status: number
  project_id: string | null
  project_name: string | null
  author_role: string | null
  orchestrator_role_id: string | null
  orchestrator_role: string | null
  pending_reapproval_reason: string | null
  planning_ticket_id: string | null
  initiator: string
  version: number
  sync_to_project_file: number
  completion_summary: string | null
  completed_at: number | null
  created_at: number
  updated_at: number
  archived_at: number | null
}

type RawFullPlanStepRow = {
  id: number
  plan_id: number
  step_key: string
  sort_order: number
  title: string
  description: string
  role: string | null
  ticket_id: string | null
}

function mapPlanRecord(r: RawFullPlanRow): PlanRecord {
  return {
    id: r.id,
    sessionId: r.session_id,
    slug: r.slug,
    title: r.title,
    summary: r.summary,
    bodyMarkdown: r.body_markdown,
    status: r.status,
    projectId: r.project_id,
    projectName: r.project_name,
    authorRole: r.author_role,
    orchestratorRoleId: r.orchestrator_role_id,
    orchestratorRole: r.orchestrator_role,
    pendingReapprovalReason: r.pending_reapproval_reason,
    planningTicketId: r.planning_ticket_id,
    initiator: r.initiator,
    version: r.version,
    syncToProjectFile: r.sync_to_project_file === 1,
    completionSummary: r.completion_summary,
    completedAt: r.completed_at,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
    archivedAt: r.archived_at,
  }
}

function mapPlanStepRecord(r: RawFullPlanStepRow): PlanStepRecord {
  return {
    id: r.id,
    planId: r.plan_id,
    stepKey: r.step_key,
    sortOrder: r.sort_order,
    title: r.title,
    description: r.description,
    role: r.role,
    ticketId: r.ticket_id,
  }
}

export function getPlanById(db: Db, planId: number): PlanRecord | undefined {
  const row = db.prepare('SELECT * FROM plan WHERE id = ?').get(planId) as
    | RawFullPlanRow
    | undefined
  return row ? mapPlanRecord(row) : undefined
}

export function getLatestPlanRef(
  db: Db,
): { id: number; slug: string; sessionId: string | null } | undefined {
  const row = db.prepare('SELECT id, slug, session_id FROM plan ORDER BY id DESC LIMIT 1').get() as
    | { id: number; slug: string; session_id: string | null }
    | undefined
  return row ? { id: row.id, slug: row.slug, sessionId: row.session_id } : undefined
}

export function findPlanIdById(db: Db, id: number): number | undefined {
  const row = db.prepare('SELECT id FROM plan WHERE id = ?').get(id) as { id: number } | undefined
  return row?.id
}

export function findPlanIdBySlug(db: Db, slug: string): number | undefined {
  const row = db.prepare('SELECT id FROM plan WHERE lower(slug) = lower(?)').get(slug) as
    | { id: number }
    | undefined
  return row?.id
}

export function planSlugExists(db: Db, slug: string, excludePlanId?: number): boolean {
  const row =
    excludePlanId !== undefined
      ? db
          .prepare('SELECT 1 FROM plan WHERE lower(slug) = lower(?) AND id != ?')
          .get(slug, excludePlanId)
      : db.prepare('SELECT 1 FROM plan WHERE lower(slug) = lower(?)').get(slug)
  return !!row
}

export function listDraftingPlanIdsByPlanningTicket(
  db: Db,
  ticketId: string,
  draftingStatusCode: number,
  limit = 2,
): number[] {
  const rows = db
    .prepare(
      'SELECT id FROM plan WHERE planning_ticket_id = ? AND status = ? ORDER BY id DESC LIMIT ?',
    )
    .all(ticketId, draftingStatusCode, limit) as unknown as { id: number }[]
  return rows.map((r) => r.id)
}

export function insertPlan(
  db: Db,
  input: {
    sessionId: string
    slug: string
    title: string
    summary: string
    bodyMarkdown: string
    status: number
    projectId: string | null
    projectName: string | null
    authorRole: string | null
    orchestratorRoleId: string | null
    orchestratorRole: string | null
    planningTicketId: string | null
    initiator: string
    syncToProjectFile: boolean
    createdAt: number
    updatedAt: number
  },
): number {
  return Number(
    db
      .prepare(
        `INSERT INTO plan
           (session_id, slug, title, summary, body_markdown, status, project_id, project_name, author_role, orchestrator_role_id, orchestrator_role, planning_ticket_id, initiator, version, sync_to_project_file, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?)`,
      )
      .run(
        input.sessionId,
        input.slug,
        input.title,
        input.summary,
        input.bodyMarkdown,
        input.status,
        input.projectId,
        input.projectName,
        input.authorRole,
        input.orchestratorRoleId,
        input.orchestratorRole,
        input.planningTicketId,
        input.initiator,
        input.syncToProjectFile ? 1 : 0,
        input.createdAt,
        input.updatedAt,
      ).lastInsertRowid,
  )
}

export function updatePlanStatus(db: Db, planId: number, status: number, updatedAt: number): void {
  db.prepare('UPDATE plan SET status = ?, updated_at = ? WHERE id = ?').run(
    status,
    updatedAt,
    planId,
  )
}

export function updatePlanCompletion(
  db: Db,
  planId: number,
  input: {
    status: number
    completionSummary: string | null
    completedAt: number
    updatedAt: number
  },
): void {
  db.prepare(
    'UPDATE plan SET status = ?, completion_summary = ?, completed_at = ?, updated_at = ? WHERE id = ?',
  ).run(input.status, input.completionSummary, input.completedAt, input.updatedAt, planId)
}

export function updatePlanFull(
  db: Db,
  planId: number,
  input: {
    slug: string
    title: string
    summary: string
    bodyMarkdown: string
    projectId: string | null
    projectName: string | null
    orchestratorRoleId: string | null
    orchestratorRole: string | null
    syncToProjectFile: boolean
    version: number
    updatedAt: number
  },
): void {
  db.prepare(
    `UPDATE plan
        SET slug = ?, title = ?, summary = ?, body_markdown = ?, project_id = ?, project_name = ?,
            orchestrator_role_id = ?, orchestrator_role = ?,
            sync_to_project_file = ?, version = ?, updated_at = ?
      WHERE id = ?`,
  ).run(
    input.slug,
    input.title,
    input.summary,
    input.bodyMarkdown,
    input.projectId,
    input.projectName,
    input.orchestratorRoleId,
    input.orchestratorRole,
    input.syncToProjectFile ? 1 : 0,
    input.version,
    input.updatedAt,
    planId,
  )
}

export function updatePlanDraftReplace(
  db: Db,
  planId: number,
  input: {
    slug: string
    title: string
    summary: string
    bodyMarkdown: string
    projectId: string | null
    projectName: string | null
    authorRole: string | null
    updatedAt: number
  },
): void {
  db.prepare(
    `UPDATE plan
        SET slug = ?, title = ?, summary = ?, body_markdown = ?, project_id = ?, project_name = ?, author_role = ?, updated_at = ?
      WHERE id = ?`,
  ).run(
    input.slug,
    input.title,
    input.summary,
    input.bodyMarkdown,
    input.projectId,
    input.projectName,
    input.authorRole,
    input.updatedAt,
    planId,
  )
}

export function updatePlanMetaAndBodyRow(
  db: Db,
  planId: number,
  input: {
    slug: string
    title: string
    summary: string
    bodyMarkdown: string
    version?: number
    updatedAt: number
  },
): void {
  if (input.version !== undefined) {
    db.prepare(
      'UPDATE plan SET slug = ?, title = ?, summary = ?, body_markdown = ?, version = ?, updated_at = ? WHERE id = ?',
    ).run(
      input.slug,
      input.title,
      input.summary,
      input.bodyMarkdown,
      input.version,
      input.updatedAt,
      planId,
    )
  } else {
    db.prepare(
      'UPDATE plan SET slug = ?, title = ?, summary = ?, body_markdown = ?, updated_at = ? WHERE id = ?',
    ).run(input.slug, input.title, input.summary, input.bodyMarkdown, input.updatedAt, planId)
  }
}

export function updatePlanBodyMarkdown(db: Db, planId: number, bodyMarkdown: string): void {
  db.prepare('UPDATE plan SET body_markdown = ? WHERE id = ?').run(bodyMarkdown, planId)
}

export function touchPlanUpdatedAt(
  db: Db,
  planId: number,
  updatedAt: number,
  version?: number,
): void {
  if (version !== undefined) {
    db.prepare('UPDATE plan SET version = ?, updated_at = ? WHERE id = ?').run(
      version,
      updatedAt,
      planId,
    )
  } else {
    db.prepare('UPDATE plan SET updated_at = ? WHERE id = ?').run(updatedAt, planId)
  }
}

export function submitPlanDraftRow(
  db: Db,
  planId: number,
  input: {
    bodyMarkdown: string
    summary: string
    status: number
    authorRoleFallback: string
    version: number
    updatedAt: number
  },
): void {
  db.prepare(
    `UPDATE plan
        SET body_markdown = ?, summary = ?, status = ?, author_role = COALESCE(author_role, ?),
            version = ?, updated_at = ?
      WHERE id = ?`,
  ).run(
    input.bodyMarkdown,
    input.summary,
    input.status,
    input.authorRoleFallback,
    input.version,
    input.updatedAt,
    planId,
  )
}

export function markPlanExecutingAfterApproval(
  db: Db,
  planId: number,
  executingCode: number,
  updatedAt: number,
): void {
  db.prepare(
    'UPDATE plan SET pending_reapproval_reason = NULL, status = CASE WHEN status IN (0, 1) THEN ? ELSE status END, updated_at = ? WHERE id = ?',
  ).run(executingCode, updatedAt, planId)
}

export function setPlanPendingReapproval(
  db: Db,
  planId: number,
  input: { status: number; reason: string; version: number; updatedAt: number },
): void {
  db.prepare(
    'UPDATE plan SET status = ?, pending_reapproval_reason = ?, version = ?, updated_at = ? WHERE id = ?',
  ).run(input.status, input.reason, input.version, input.updatedAt, planId)
}

export function setPlanArchiveState(
  db: Db,
  planId: number,
  input: { status: number; archivedAt: number | null; updatedAt: number },
): void {
  db.prepare('UPDATE plan SET status = ?, archived_at = ?, updated_at = ? WHERE id = ?').run(
    input.status,
    input.archivedAt,
    input.updatedAt,
    planId,
  )
}

export function bindPlanPlanningTicket(
  db: Db,
  planId: number,
  planningTicketId: string,
  status: number,
  updatedAt: number,
): void {
  db.prepare('UPDATE plan SET planning_ticket_id = ?, status = ?, updated_at = ? WHERE id = ?').run(
    planningTicketId,
    status,
    updatedAt,
    planId,
  )
}

export function deletePlanRow(db: Db, planId: number): void {
  db.prepare('DELETE FROM plan WHERE id = ?').run(planId)
}

export function backfillPlanProjectIdsRows(
  db: Db,
  pairs: readonly { id: string; name: string }[],
): number {
  let updated = 0
  const stmt = db.prepare(
    'UPDATE plan SET project_id = ? WHERE project_id IS NULL AND project_name = ?',
  )
  for (const p of pairs) {
    updated += Number(stmt.run(p.id, p.name).changes)
  }
  return updated
}

export function renamePlanProjectRows(
  db: Db,
  fromName: string,
  toName: string,
  projectId?: string,
): number {
  if (!toName) return 0
  if (projectId) {
    if (fromName && fromName !== toName) {
      return Number(
        db
          .prepare(
            'UPDATE plan SET project_id = ?, project_name = ? WHERE project_id = ? OR project_name = ?',
          )
          .run(projectId, toName, projectId, fromName).changes,
      )
    }
    return Number(
      db.prepare('UPDATE plan SET project_name = ? WHERE project_id = ?').run(toName, projectId)
        .changes,
    )
  }
  if (!fromName || fromName === toName) return 0
  return Number(
    db.prepare('UPDATE plan SET project_name = ? WHERE project_name = ?').run(toName, fromName)
      .changes,
  )
}

export function renamePlanOrchestratorRoleRows(
  db: Db,
  fromName: string,
  toName: string,
  roleId?: string,
): number {
  if (!fromName || !toName || fromName === toName) return 0
  if (roleId) {
    return Number(
      db
        .prepare(
          'UPDATE plan SET orchestrator_role_id = ?, orchestrator_role = ? WHERE orchestrator_role_id = ? OR orchestrator_role = ?',
        )
        .run(roleId, toName, roleId, fromName).changes,
    )
  }
  return Number(
    db
      .prepare('UPDATE plan SET orchestrator_role = ? WHERE orchestrator_role = ?')
      .run(toName, fromName).changes,
  )
}

export interface PlanListFilter {
  matchedProjectId?: string
  matchedProjectName?: string
  projectId?: string
  projectName?: string
  statusCode?: number
  excludeStatusCode?: number
  initiator?: string
}

const PLAN_LIST_ORDER_BY_SQL = `ORDER BY
          CASE status
            WHEN 3 THEN 0
            WHEN 7 THEN 1
            WHEN 1 THEN 2
            WHEN 0 THEN 3
            WHEN 2 THEN 4
            WHEN 4 THEN 5
            WHEN 5 THEN 6
            ELSE 7
          END ASC,
          updated_at DESC,
          id DESC`

function buildPlanListWhereAndParams(filter: PlanListFilter): {
  where: string
  params: (string | number)[]
} {
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (filter.matchedProjectId && filter.matchedProjectName) {
    clauses.push('(project_id = ? OR (project_id IS NULL AND project_name = ?))')
    params.push(filter.matchedProjectId, filter.matchedProjectName)
  } else if (filter.projectId) {
    clauses.push('project_id = ?')
    params.push(filter.projectId)
  } else if (filter.projectName) {
    clauses.push('project_name = ?')
    params.push(filter.projectName)
  }
  if (filter.statusCode !== undefined) {
    clauses.push('status = ?')
    params.push(filter.statusCode)
  } else if (filter.excludeStatusCode !== undefined) {
    clauses.push('status != ?')
    params.push(filter.excludeStatusCode)
  }
  if (filter.initiator !== undefined) {
    clauses.push('TRIM(initiator) = ?')
    params.push(filter.initiator.trim())
  }
  return {
    where: clauses.length ? `WHERE ${clauses.join(' AND ')}` : '',
    params,
  }
}

export function listPlanRows(db: Db, filter: PlanListFilter): PlanRecord[] {
  const { where, params } = buildPlanListWhereAndParams(filter)
  const rows = db
    .prepare(
      `SELECT * FROM plan ${where}
        ${PLAN_LIST_ORDER_BY_SQL}`,
    )
    .all(...params) as unknown as RawFullPlanRow[]
  return rows.map(mapPlanRecord)
}

type RawPlanSummaryRow = {
  id: number
  session_id: string | null
  slug: string
  title: string
  summary: string
  has_body_markdown: number
  status: number
  project_id: string | null
  project_name: string | null
  author_role: string | null
  orchestrator_role_id: string | null
  orchestrator_role: string | null
  pending_reapproval_reason: string | null
  planning_ticket_id: string | null
  initiator: string
  version: number
  sync_to_project_file: number
  has_completion_summary: number
  created_at: number
  updated_at: number
  archived_at: number | null
}

const NON_EMPTY_GLOB_SQL =
  "'*[^ ' || char(9) || char(10) || char(11) || char(12) || char(13) || ']*'"

export function listPlanSummaryRows(db: Db, filter: PlanListFilter): PlanSummaryRow[] {
  const { where, params } = buildPlanListWhereAndParams(filter)
  const rows = db
    .prepare(
      `SELECT
          id,
          session_id,
          slug,
          title,
          summary,
          CASE WHEN body_markdown GLOB ${NON_EMPTY_GLOB_SQL} THEN 1 ELSE 0 END AS has_body_markdown,
          status,
          project_id,
          project_name,
          author_role,
          orchestrator_role_id,
          orchestrator_role,
          pending_reapproval_reason,
          planning_ticket_id,
          initiator,
          version,
          sync_to_project_file,
          CASE WHEN COALESCE(completion_summary, '') GLOB ${NON_EMPTY_GLOB_SQL} THEN 1 ELSE 0 END AS has_completion_summary,
          created_at,
          updated_at,
          archived_at
        FROM plan ${where}
        ${PLAN_LIST_ORDER_BY_SQL}`,
    )
    .all(...params) as unknown as RawPlanSummaryRow[]
  return rows.map((r) => ({
    id: r.id,
    sessionId: r.session_id,
    slug: r.slug,
    title: r.title,
    summary: r.summary,
    hasBodyMarkdown: r.has_body_markdown === 1,
    status: r.status,
    projectId: r.project_id,
    projectName: r.project_name,
    authorRole: r.author_role,
    orchestratorRoleId: r.orchestrator_role_id,
    orchestratorRole: r.orchestrator_role,
    pendingReapprovalReason: r.pending_reapproval_reason,
    planningTicketId: r.planning_ticket_id,
    initiator: r.initiator,
    version: r.version,
    syncToProjectFile: r.sync_to_project_file === 1,
    hasCompletionSummary: r.has_completion_summary === 1,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
    archivedAt: r.archived_at,
  }))
}

export function listPlanStepsWithDeps(
  db: Db,
  planId: number,
): { rows: PlanStepRecord[]; depsByStepId: Map<number, string[]> } {
  const rawRows = db
    .prepare('SELECT * FROM plan_step WHERE plan_id = ? ORDER BY sort_order ASC, id ASC')
    .all(planId) as unknown as RawFullPlanStepRow[]
  const rows = rawRows.map(mapPlanStepRecord)
  const keyById = new Map<number, string>()
  for (const r of rows) keyById.set(r.id, r.stepKey)
  const depsByStepId = new Map<number, string[]>()
  if (rows.length > 0) {
    const depRows = db
      .prepare(
        `SELECT d.step_id, d.depends_on_step_id
           FROM plan_step_dep d
           JOIN plan_step s ON s.id = d.step_id
          WHERE s.plan_id = ?
          ORDER BY d.depends_on_step_id ASC`,
      )
      .all(planId) as unknown as { step_id: number; depends_on_step_id: number }[]
    for (const d of depRows) {
      const depKey = keyById.get(d.depends_on_step_id)
      if (!depKey) continue
      const list = depsByStepId.get(d.step_id) ?? []
      list.push(depKey)
      depsByStepId.set(d.step_id, list)
    }
  }
  return { rows, depsByStepId }
}

export function replacePlanStepsAndDeps(
  db: Db,
  planId: number,
  steps: readonly PlanStepWriteInput[],
  preserveBound = true,
): { ok: true } | { ok: false; error: string } {
  const existing = db
    .prepare('SELECT * FROM plan_step WHERE plan_id = ? ORDER BY sort_order ASC, id ASC')
    .all(planId) as unknown as RawFullPlanStepRow[]
  const existingByKey = new Map<string, RawFullPlanStepRow>()
  for (const r of existing) existingByKey.set(r.step_key, r)
  const incomingKeys = new Set(steps.map((s) => s.stepKey))

  if (preserveBound) {
    for (const r of existing) {
      if (r.ticket_id && !incomingKeys.has(r.step_key)) {
        return {
          ok: false,
          error: `cannot remove step ${r.step_key}: already bound to ticket ${r.ticket_id}`,
        }
      }
    }
  }

  for (const r of existing) {
    if (!incomingKeys.has(r.step_key)) {
      db.prepare('DELETE FROM plan_step WHERE id = ?').run(r.id)
    }
  }

  const idByKey = new Map<string, number>()
  const ins = db.prepare(
    'INSERT INTO plan_step (plan_id, step_key, sort_order, title, description, role, ticket_id) VALUES (?, ?, ?, ?, ?, ?, NULL)',
  )
  const upd = db.prepare(
    'UPDATE plan_step SET sort_order = ?, title = ?, description = ?, role = ? WHERE id = ?',
  )
  for (let i = 0; i < steps.length; i++) {
    const s = steps[i]
    const prev = existingByKey.get(s.stepKey)
    if (prev) {
      upd.run(i, s.title, s.description, s.role ?? null, prev.id)
      idByKey.set(s.stepKey, prev.id)
    } else {
      const id = Number(
        ins.run(planId, s.stepKey, i, s.title, s.description, s.role ?? null).lastInsertRowid,
      )
      idByKey.set(s.stepKey, id)
    }
  }

  db.prepare(
    'DELETE FROM plan_step_dep WHERE step_id IN (SELECT id FROM plan_step WHERE plan_id = ?)',
  ).run(planId)
  const insDep = db.prepare(
    'INSERT OR IGNORE INTO plan_step_dep (step_id, depends_on_step_id) VALUES (?, ?)',
  )
  for (const s of steps) {
    const sid = idByKey.get(s.stepKey)
    if (!sid) continue
    for (const depKey of s.dependsOn) {
      const depId = idByKey.get(depKey)
      if (depId) insDep.run(sid, depId)
    }
  }
  return { ok: true }
}

export function getPlanStepByKey(
  db: Db,
  planId: number,
  stepKey: string,
): { id: number; ticketId: string | null } | undefined {
  const row = db
    .prepare('SELECT id, ticket_id FROM plan_step WHERE plan_id = ? AND step_key = ?')
    .get(planId, stepKey) as { id: number; ticket_id: string | null } | undefined
  return row ? { id: row.id, ticketId: row.ticket_id } : undefined
}

export function bindPlanStepTicket(db: Db, stepId: number, ticketId: string): void {
  db.prepare('UPDATE plan_step SET ticket_id = ? WHERE id = ?').run(ticketId, stepId)
}

export function countPlanSteps(db: Db, planId: number, filter: 'expanded' | 'unexpanded'): number {
  const sql =
    filter === 'expanded'
      ? 'SELECT COUNT(*) AS n FROM plan_step WHERE plan_id = ? AND ticket_id IS NOT NULL'
      : 'SELECT COUNT(*) AS n FROM plan_step WHERE plan_id = ? AND ticket_id IS NULL'
  const row = db.prepare(sql).get(planId) as { n: number } | undefined
  return row?.n ?? 0
}

export function listPlanStepRolesAndTickets(
  db: Db,
  planId: number,
): { id: number; role: string | null; ticketId: string | null }[] {
  const rows = db
    .prepare(
      'SELECT id, role, ticket_id FROM plan_step WHERE plan_id = ? ORDER BY sort_order ASC, id ASC',
    )
    .all(planId) as unknown as { id: number; role: string | null; ticket_id: string | null }[]
  return rows.map((r) => ({ id: r.id, role: r.role, ticketId: r.ticket_id }))
}

export function listPlanStepRolesAndTicketsForPlans(
  db: Db,
  planIds: readonly number[],
): Map<number, { id: number; role: string | null; ticketId: string | null }[]> {
  const unique = [...new Set(planIds.filter((id) => Number.isFinite(id)))]
  const out = new Map<number, { id: number; role: string | null; ticketId: string | null }[]>()
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(
        `SELECT plan_id, id, role, ticket_id
           FROM plan_step
          WHERE plan_id IN (${placeholders})
          ORDER BY sort_order ASC, id ASC`,
      )
      .all(...chunk) as unknown as {
      plan_id: number
      id: number
      role: string | null
      ticket_id: string | null
    }[]
    for (const r of rows) {
      let list = out.get(r.plan_id)
      if (!list) {
        list = []
        out.set(r.plan_id, list)
      }
      list.push({ id: r.id, role: r.role, ticketId: r.ticket_id })
    }
  }
  return out
}

export function insertPlanActivity(
  db: Db,
  input: { planId: number; turnId: string; kind: string; text: string; at: number },
): number {
  return Number(
    db
      .prepare(
        'INSERT INTO plan_activity (plan_id, turn_id, kind, text, at) VALUES (?, ?, ?, ?, ?)',
      )
      .run(input.planId, input.turnId, input.kind, input.text, input.at).lastInsertRowid,
  )
}

export function listPlanActivityAfter(
  db: Db,
  planId: number,
  afterId: number,
  limit = 200,
): PlanActivityRecord[] {
  const rows = db
    .prepare(
      'SELECT id, plan_id, turn_id, kind, text, at FROM plan_activity WHERE plan_id = ? AND id > ? ORDER BY id ASC LIMIT ?',
    )
    .all(planId, afterId, limit) as unknown as {
    id: number
    plan_id: number
    turn_id: string
    kind: string
    text: string
    at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    planId: r.plan_id,
    turnId: r.turn_id,
    kind: r.kind,
    text: r.text,
    at: r.at,
  }))
}

export type PlanArtifactKind = 'document' | 'report' | 'pr' | 'file' | 'link' | 'diff'

export interface PlanArtifactRecord {
  id: number
  planId: number
  key: string
  kind: PlanArtifactKind
  title: string
  body: string | null
  hasBody?: boolean
  pr: string | null
  filePath: string | null
  links: string[]
  diffTargets?: GitDiffTarget[]
  sourceTicketId: string | null
  sourceReportId: number | null
  role: string | null
  createdAt: number
  updatedAt: number
}

export interface PlanArtifactWithPlanRecord extends PlanArtifactRecord {
  planSlug: string
  planTitle: string
  planProject: string | null
  planProjectId: string | null
  planInitiator: string | null
}

type RawPlanArtifactRow = {
  id: number
  plan_id: number
  key: string
  kind: string
  title: string
  body?: string | null
  has_body?: number | boolean
  pr: string | null
  file_path: string | null
  links_json: string
  meta_json?: string | null
  source_ticket_id: string | null
  source_report_id: number | null
  role: string | null
  created_at: number
  updated_at: number
}

function parseArtifactLinks(raw: string): string[] {
  try {
    const parsed = JSON.parse(raw) as unknown
    return Array.isArray(parsed) ? parsed.map((x) => String(x).trim()).filter(Boolean) : []
  } catch {
    return []
  }
}

function parseArtifactDiffTargets(raw: string | null | undefined): GitDiffTarget[] | undefined {
  if (!raw) return undefined
  try {
    const parsed = JSON.parse(raw) as { diffTargets?: unknown }
    const cleaned = cleanGitDiffTargets(parsed?.diffTargets)
    return cleaned.length > 0 ? cleaned : undefined
  } catch {
    return undefined
  }
}

function mapPlanArtifactRow(r: RawPlanArtifactRow, includeBody = true): PlanArtifactRecord {
  const diffTargets = parseArtifactDiffTargets(r.meta_json)
  return {
    id: r.id,
    planId: r.plan_id,
    key: r.key,
    kind: r.kind as PlanArtifactKind,
    title: r.title,
    body: includeBody ? (r.body ?? null) : null,
    ...(includeBody ? {} : { hasBody: Boolean(r.has_body) }),
    pr: r.pr,
    filePath: r.file_path,
    links: parseArtifactLinks(r.links_json),
    ...(diffTargets ? { diffTargets } : {}),
    sourceTicketId: r.source_ticket_id,
    sourceReportId: r.source_report_id,
    role: r.role,
    createdAt: r.created_at,
    updatedAt: r.updated_at,
  }
}

export function upsertPlanArtifact(
  db: Db,
  input: {
    planId: number
    key: string
    kind: PlanArtifactKind
    title: string
    body?: string | null
    pr?: string | null
    filePath?: string | null
    links?: string[]
    diffTargets?: GitDiffTarget[]
    sourceTicketId?: string | null
    sourceReportId?: number | null
    role?: string | null
    at: number
  },
): PlanArtifactRecord {
  const metaJson =
    input.diffTargets && input.diffTargets.length > 0
      ? JSON.stringify({ diffTargets: input.diffTargets })
      : null
  db.prepare(
    `INSERT INTO plan_artifact (
       plan_id, key, kind, title, body, pr, file_path, links_json, meta_json,
       source_ticket_id, source_report_id, role, created_at, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT(plan_id, key) DO UPDATE SET
       kind = excluded.kind,
       title = excluded.title,
       body = excluded.body,
       pr = excluded.pr,
       file_path = excluded.file_path,
       links_json = excluded.links_json,
       meta_json = excluded.meta_json,
       source_ticket_id = excluded.source_ticket_id,
       source_report_id = excluded.source_report_id,
       role = excluded.role,
       updated_at = excluded.updated_at`,
  ).run(
    input.planId,
    input.key,
    input.kind,
    input.title,
    input.body ?? null,
    input.pr ?? null,
    input.filePath ?? null,
    JSON.stringify(input.links ?? []),
    metaJson,
    input.sourceTicketId ?? null,
    input.sourceReportId ?? null,
    input.role ?? null,
    input.at,
    input.at,
  )
  const row = db
    .prepare('SELECT * FROM plan_artifact WHERE plan_id = ? AND key = ?')
    .get(input.planId, input.key) as unknown as RawPlanArtifactRow
  return mapPlanArtifactRow(row)
}

export function deletePlanArtifact(db: Db, planId: number, key: string): boolean {
  if (!tableExists(db, 'plan_artifact')) return false
  const res = db.prepare('DELETE FROM plan_artifact WHERE plan_id = ? AND key = ?').run(planId, key)
  return Number(res.changes ?? 0) > 0
}

export function listPlanArtifacts(
  db: Db,
  planId: number,
  opts?: { includeBody?: boolean },
): PlanArtifactRecord[] {
  if (!tableExists(db, 'plan_artifact')) return []
  const includeBody = opts?.includeBody !== false
  const projection = includeBody
    ? '*'
    : `id, plan_id, key, kind, title,
      (body IS NOT NULL AND TRIM(body, char(9, 10, 13, 32)) != '') AS has_body,
      pr, file_path, links_json, meta_json,
      source_ticket_id, source_report_id, role, created_at, updated_at`
  const rows = db
    .prepare(
      `SELECT ${projection} FROM plan_artifact WHERE plan_id = ? ORDER BY updated_at DESC, id DESC`,
    )
    .all(planId) as unknown as RawPlanArtifactRow[]
  return rows.map((row) => mapPlanArtifactRow(row, includeBody))
}

export function getPlanArtifactBodiesByIds(
  db: Db,
  ids: readonly number[],
): Map<number, { body: string | null; filePath: string | null }> {
  const out = new Map<number, { body: string | null; filePath: string | null }>()
  if (!tableExists(db, 'plan_artifact')) return out
  const unique = [...new Set(ids.filter((id) => Number.isInteger(id) && id > 0))]
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(`SELECT id, body, file_path FROM plan_artifact WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as {
      id: number
      body: string | null
      file_path: string | null
    }[]
    for (const r of rows) {
      out.set(r.id, { body: r.body, filePath: r.file_path })
    }
  }
  return out
}

export function listPlanArtifactDiffTargets(db: Db, planId: number): GitDiffTarget[] {
  if (!tableExists(db, 'plan_artifact')) return []
  const rows = db
    .prepare(
      `SELECT json_extract(meta_json, '$.diffTargets') AS diff_targets
         FROM plan_artifact
        WHERE plan_id = ?
          AND meta_json IS NOT NULL
          AND json_valid(meta_json)
          AND json_type(meta_json, '$.diffTargets') = 'array'
          AND json_array_length(meta_json, '$.diffTargets') > 0
        ORDER BY updated_at DESC, id DESC`,
    )
    .all(planId) as unknown as { diff_targets: string | null }[]
  return parseExtractedDiffTargetRows(rows)
}

export function listPlanArtifactCountRowsForPlans(
  db: Db,
  planIds: readonly number[],
): Map<number, PlanArtifactCountRow[]> {
  const out = new Map<number, PlanArtifactCountRow[]>()
  if (!tableExists(db, 'plan_artifact')) return out
  const unique = [...new Set(planIds.filter((id) => Number.isFinite(id)))]
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(
        `SELECT plan_id, source_report_id, pr
           FROM plan_artifact
          WHERE plan_id IN (${placeholders})
          ORDER BY updated_at DESC, id DESC`,
      )
      .all(...chunk) as unknown as {
      plan_id: number
      source_report_id: number | null
      pr: string | null
    }[]
    for (const r of rows) {
      let list = out.get(r.plan_id)
      if (!list) {
        list = []
        out.set(r.plan_id, list)
      }
      list.push({
        planId: r.plan_id,
        sourceReportId: r.source_report_id,
        pr: r.pr,
      })
    }
  }
  return out
}

export interface ListPlanArtifactsFilter {
  planId?: number
  initiator?: string
  excludeHandoff?: boolean
  limit?: number
}

export interface PlanArtifactDedupRef {
  sourceReportId: number | null
  pr: string | null
}

export function listPlanArtifactDedupRefs(
  db: Db,
  filter?: Pick<ListPlanArtifactsFilter, 'planId' | 'initiator' | 'excludeHandoff'>,
): PlanArtifactDedupRef[] {
  const trimmedInitiator = filter?.initiator !== undefined ? filter.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return []
  if (!tableExists(db, 'plan_artifact')) return []

  const clauses: string[] = ['(pa.source_report_id IS NOT NULL OR pa.pr IS NOT NULL)']
  const params: (string | number)[] = []
  let joinSql = ''

  if (typeof filter?.planId === 'number') {
    clauses.push('pa.plan_id = ?')
    params.push(filter.planId)
  }
  if (trimmedInitiator !== undefined) {
    joinSql = '\n         JOIN plan p ON p.id = pa.plan_id'
    clauses.push('trim(p.initiator) = ?')
    params.push(trimmedInitiator)
  }
  if (filter?.excludeHandoff) {
    clauses.push("pa.kind != 'handoff'")
  }

  const rows = db
    .prepare(
      `SELECT pa.source_report_id, pa.pr
         FROM plan_artifact pa${joinSql}
        WHERE ${clauses.join(' AND ')}`,
    )
    .all(...params) as unknown as {
    source_report_id: number | null
    pr: string | null
  }[]
  return rows.map((r) => ({
    sourceReportId: r.source_report_id,
    pr: r.pr,
  }))
}

export function listAllPlanArtifacts(
  db: Db,
  filter?: ListPlanArtifactsFilter,
): PlanArtifactWithPlanRecord[] {
  const trimmedInitiator = filter?.initiator !== undefined ? filter.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return []
  if (!tableExists(db, 'plan_artifact')) return []
  type RawWithPlan = RawPlanArtifactRow & {
    plan_slug: string
    plan_title: string
    plan_project: string | null
    plan_project_id: string | null
    plan_initiator: string | null
  }
  const clauses: string[] = []
  const params: (string | number)[] = []
  if (typeof filter?.planId === 'number') {
    clauses.push('pa.plan_id = ?')
    params.push(filter.planId)
  }
  if (trimmedInitiator !== undefined) {
    clauses.push('trim(p.initiator) = ?')
    params.push(trimmedInitiator)
  }
  if (filter?.excludeHandoff) {
    clauses.push("pa.kind != 'handoff'")
  }
  const whereSql = clauses.length > 0 ? `\n        WHERE ${clauses.join(' AND ')}` : ''
  const flooredLimit =
    typeof filter?.limit === 'number' && Number.isFinite(filter.limit) && filter.limit > 0
      ? Math.floor(filter.limit)
      : undefined
  if (flooredLimit === 0) return []
  const limitSql = flooredLimit !== undefined ? ' LIMIT ?' : ''
  if (flooredLimit !== undefined) params.push(flooredLimit)

  const rows = db
    .prepare(
      `SELECT pa.*, p.slug AS plan_slug, p.title AS plan_title, p.project_name AS plan_project, p.project_id AS plan_project_id, p.initiator AS plan_initiator
         FROM plan_artifact pa
         JOIN plan p ON p.id = pa.plan_id${whereSql}
        ORDER BY pa.updated_at DESC, pa.id ASC${limitSql}`,
    )
    .all(...params) as unknown as RawWithPlan[]
  return rows.map((r) => ({
    ...mapPlanArtifactRow(r),
    planSlug: r.plan_slug,
    planTitle: r.plan_title,
    planProject: r.plan_project ?? null,
    planProjectId: r.plan_project_id ?? null,
    planInitiator: r.plan_initiator ?? null,
  }))
}

export function getPlanArtifactById(
  db: Db,
  artifactId: number,
  opts?: { planId?: number; initiator?: string; excludeHandoff?: boolean },
): PlanArtifactWithPlanRecord | null {
  if (!Number.isInteger(artifactId) || artifactId <= 0) return null
  const trimmedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return null
  if (!tableExists(db, 'plan_artifact')) return null
  type RawWithPlan = RawPlanArtifactRow & {
    plan_slug: string
    plan_title: string
    plan_project: string | null
    plan_project_id: string | null
    plan_initiator: string | null
  }
  const clauses: string[] = ['pa.id = ?']
  const params: (string | number)[] = [artifactId]
  if (typeof opts?.planId === 'number') {
    clauses.push('pa.plan_id = ?')
    params.push(opts.planId)
  }
  if (trimmedInitiator !== undefined) {
    clauses.push('trim(p.initiator) = ?')
    params.push(trimmedInitiator)
  }
  if (opts?.excludeHandoff) {
    clauses.push("pa.kind != 'handoff'")
  }
  const row = db
    .prepare(
      `SELECT pa.*, p.slug AS plan_slug, p.title AS plan_title, p.project_name AS plan_project, p.project_id AS plan_project_id, p.initiator AS plan_initiator
         FROM plan_artifact pa
         JOIN plan p ON p.id = pa.plan_id
        WHERE ${clauses.join(' AND ')}
        LIMIT 1`,
    )
    .get(...params) as unknown as RawWithPlan | undefined
  if (!row) return null
  return {
    ...mapPlanArtifactRow(row),
    planSlug: row.plan_slug,
    planTitle: row.plan_title,
    planProject: row.plan_project ?? null,
    planProjectId: row.plan_project_id ?? null,
    planInitiator: row.plan_initiator ?? null,
  }
}

export function listPlanArtifactsWithPr(
  db: Db,
  opts?: { planId?: number; initiator?: string; excludeHandoff?: boolean },
): PlanArtifactWithPlanRecord[] {
  const trimmedInitiator = opts?.initiator !== undefined ? opts.initiator.trim() : undefined
  if (trimmedInitiator !== undefined && !trimmedInitiator) return []
  if (!tableExists(db, 'plan_artifact')) return []
  type RawWithPlan = RawPlanArtifactRow & {
    plan_slug: string
    plan_title: string
    plan_project: string | null
    plan_project_id: string | null
    plan_initiator: string | null
  }
  const clauses: string[] = ['pa.pr IS NOT NULL', "trim(pa.pr) != ''"]
  const params: (string | number)[] = []
  if (typeof opts?.planId === 'number') {
    clauses.push('pa.plan_id = ?')
    params.push(opts.planId)
  }
  if (trimmedInitiator !== undefined) {
    clauses.push('trim(p.initiator) = ?')
    params.push(trimmedInitiator)
  }
  if (opts?.excludeHandoff) {
    clauses.push("pa.kind != 'handoff'")
  }
  const rows = db
    .prepare(
      `SELECT pa.*, p.slug AS plan_slug, p.title AS plan_title, p.project_name AS plan_project, p.project_id AS plan_project_id, p.initiator AS plan_initiator
         FROM plan_artifact pa
         JOIN plan p ON p.id = pa.plan_id
        WHERE ${clauses.join(' AND ')}
        ORDER BY pa.updated_at DESC, pa.id ASC`,
    )
    .all(...params) as unknown as RawWithPlan[]
  return rows.map((r) => ({
    ...mapPlanArtifactRow(r),
    planSlug: r.plan_slug,
    planTitle: r.plan_title,
    planProject: r.plan_project ?? null,
    planProjectId: r.plan_project_id ?? null,
    planInitiator: r.plan_initiator ?? null,
  }))
}
