// Parity and regression tests for projected plan summary rows and batched artifact counting:
// - Exact parity between listPlans() and getPlanDetail() across curated artifacts, PR duplicates,
//   handoff reports, long-lived tickets, untyped deliverables, worker/role suppression, whitespace
//   body/summary edge cases, filters, and ordering.
// - SQL projection guard ensuring listPlans() transfers zero body_markdown, completion_summary, or
//   plan_artifact.body text and executes a constant O(1) number of queries regardless of plan count.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import {
  getPlanDetail,
  listPlans,
  PLAN_STATUS_CODE,
  type PlanSummaryView,
} from '../../src/hub/orchestration/plans/plans.ts'
import { listPlanSummaryRows } from '../../src/hub/repos/plans.ts'
import { listDeliverableCountReportRowsForTickets } from '../../src/hub/repos/assignments.ts'
import {
  countPlanExecutionArtifactsFromBatch,
  extractDeliverableCountItemsByTicket,
} from '../../src/hub/inspect/views.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import type { ProjectConfig, RoleConfig } from '../../src/config/defaults.ts'

function captureSql<T>(db: Db, fn: () => T): { result: T; sqls: string[] } {
  const sqls: string[] = []
  const orig = db.prepare.bind(db)
  const wrapped = ((sql: string) => {
    sqls.push(sql)
    return orig(sql)
  }) as Db['prepare']
  db.prepare = wrapped
  try {
    const result = fn()
    return { result, sqls }
  } finally {
    db.prepare = orig
  }
}

function insertPlan(
  db: Db,
  opts: {
    slug: string
    title?: string
    summary?: string
    bodyMarkdown?: string
    status?: number
    projectId?: string | null
    projectName?: string | null
    authorRole?: string | null
    orchestratorRoleId?: string | null
    orchestratorRole?: string | null
    planningTicketId?: string | null
    completionSummary?: string | null
    createdAt?: number
    updatedAt?: number
    archivedAt?: number | null
  },
): number {
  return Number(
    db
      .prepare(
        `INSERT INTO plan (
           slug, title, summary, body_markdown, status, project_id, project_name,
           author_role, orchestrator_role_id, orchestrator_role, planning_ticket_id,
           initiator, version, sync_to_project_file, completion_summary,
           created_at, updated_at, archived_at
         ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'alice', 1, 0, ?, ?, ?, ?)`,
      )
      .run(
        opts.slug,
        opts.title ?? opts.slug,
        opts.summary ?? `summary:${opts.slug}`,
        opts.bodyMarkdown ?? '',
        opts.status ?? PLAN_STATUS_CODE.executing,
        opts.projectId ?? null,
        opts.projectName ?? null,
        opts.authorRole ?? null,
        opts.orchestratorRoleId ?? null,
        opts.orchestratorRole ?? null,
        opts.planningTicketId ?? null,
        opts.completionSummary ?? null,
        opts.createdAt ?? 10_000,
        opts.updatedAt ?? 20_000,
        opts.archivedAt ?? null,
      ).lastInsertRowid,
  )
}

function insertTicket(
  db: Db,
  opts: {
    id: string
    planId: number
    shortName?: string
    role?: string
    longLived?: boolean
    ended?: boolean
    archived?: boolean
    createdAt?: number
  },
): void {
  db.prepare(
    `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, created_at)
     VALUES (?, ?, ?, ?, '[]', ?, ?, ?, ?, ?)`,
  ).run(
    opts.id,
    opts.shortName ?? opts.id,
    JSON.stringify({ triggerId: `tr-${opts.id}`, ...(opts.longLived ? { longLived: true } : {}) }),
    JSON.stringify({ source: 'cli', thread: `cli:${opts.id}` }),
    opts.ended ? JSON.stringify({ reason: 'done' }) : null,
    opts.archived ? JSON.stringify({ by: 'alice', at: 25_000 }) : null,
    JSON.stringify({
      capability: 'default',
      dataClass: 'internal',
      initiator: 'alice',
      source: 'cli',
      ...(opts.role ? { role: opts.role } : {}),
    }),
    opts.planId,
    opts.createdAt ?? 15_000,
  )
}

function insertAssignment(
  db: Db,
  opts: {
    id: string
    ticketId: string
    status?: string
    role?: 'work' | 'review'
    createdAt?: number
  },
): void {
  db.prepare(
    `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, accepted, attempt, created_at)
     VALUES (?, ?, ?, ?, 'do work', '[]', 1, 1, ?)`,
  ).run(
    opts.id,
    opts.ticketId,
    opts.status ?? 'ended',
    opts.role ?? 'work',
    opts.createdAt ?? 16_000,
  )
}

function insertReport(
  db: Db,
  opts: {
    ticketId: string
    assignmentId: string
    status?: string
    origin?: string | null
    data: Record<string, unknown>
    at?: number
  },
): number {
  return Number(
    db
      .prepare(
        'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
      )
      .run(
        opts.ticketId,
        opts.assignmentId,
        opts.status ?? 'ready',
        JSON.stringify(opts.data),
        opts.at ?? 17_000,
        opts.origin ?? null,
      ).lastInsertRowid,
  )
}

function insertCuratedArtifact(
  db: Db,
  opts: {
    planId: number
    key: string
    kind?: string
    title?: string
    body?: string | null
    pr?: string | null
    sourceTicketId?: string | null
    sourceReportId?: number | null
    updatedAt?: number
  },
): void {
  db.prepare(
    `INSERT INTO plan_artifact (
       plan_id, key, kind, title, body, pr, file_path, links_json,
       source_ticket_id, source_report_id, role, created_at, updated_at
     ) VALUES (?, ?, ?, ?, ?, ?, NULL, '[]', ?, ?, 'coder', ?, ?)`,
  ).run(
    opts.planId,
    opts.key,
    opts.kind ?? 'document',
    opts.title ?? `Artifact ${opts.key}`,
    opts.body ?? 'Detailed curated markdown body',
    opts.pr ?? null,
    opts.sourceTicketId ?? null,
    opts.sourceReportId ?? null,
    opts.updatedAt ?? 18_000,
    opts.updatedAt ?? 18_000,
  )
}

function summaryOnly(detail: NonNullable<ReturnType<typeof getPlanDetail>>): PlanSummaryView {
  return {
    id: detail.id,
    sessionId: detail.sessionId,
    sessionActive: detail.sessionActive,
    slug: detail.slug,
    title: detail.title,
    summary: detail.summary,
    status: detail.status,
    ...(detail.projectId ? { projectId: detail.projectId } : {}),
    ...(detail.project ? { project: detail.project } : {}),
    ...(detail.authorRole ? { authorRole: detail.authorRole } : {}),
    ...(detail.orchestratorRoleId ? { orchestratorRoleId: detail.orchestratorRoleId } : {}),
    ...(detail.orchestratorRole ? { orchestratorRole: detail.orchestratorRole } : {}),
    ...(detail.pendingReapprovalReason
      ? { pendingReapprovalReason: detail.pendingReapprovalReason }
      : {}),
    ...(detail.planningTicketId ? { planningTicketId: detail.planningTicketId } : {}),
    initiator: detail.initiator,
    version: detail.version,
    syncToProjectFile: detail.syncToProjectFile,
    stepCount: detail.stepCount,
    expandedStepCount: detail.expandedStepCount,
    completedTaskCount: detail.completedTaskCount,
    totalTaskCount: detail.totalTaskCount,
    backlogTaskCount: detail.backlogTaskCount,
    needsAttentionCount: detail.needsAttentionCount,
    artifactCount: detail.artifactCount,
    roles: detail.roles,
    createdAt: detail.createdAt,
    updatedAt: detail.updatedAt,
    ...(typeof detail.archivedAt === 'number' ? { archivedAt: detail.archivedAt } : {}),
    ...(typeof detail.snoozedUntil === 'number' ? { snoozedUntil: detail.snoozedUntil } : {}),
  }
}

test('listPlans matches getPlanDetail (including artifactCount) across curated artifacts, PR duplicates, handoffs, long-lived tickets, untyped deliverables, and whitespace fields', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const projects: ProjectConfig[] = [
    { id: 'prj_alpha', name: 'alpha', kind: 'local', path: '/tmp/alpha' },
    { id: 'prj_beta', name: 'beta', kind: 'local', path: '/tmp/beta' },
  ]
  const roles: RoleConfig[] = [
    {
      id: 'role_arch',
      name: 'architect',
      prompt: 'arch',
      model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5' },
      workers: [],
      collaboration: 'solo',
    },
  ]
  const ctx = { db, now: () => now, projects, roles }

  // Plan 1: Curated artifacts + sourceReportId override + PR normalization duplicate + curatedHidesUntyped + planningTicketId excluded
  const p1 = insertPlan(db, {
    slug: 'curated-and-dedup',
    bodyMarkdown: '# Plan 1 Body',
    status: PLAN_STATUS_CODE.executing,
    projectId: 'prj_alpha',
    projectName: 'alpha',
    authorRole: 'architect',
    orchestratorRoleId: 'role_arch',
    planningTicketId: 'T-P1-PLAN',
    updatedAt: 50_000,
  })
  // Planning ticket report should be excluded
  insertTicket(db, { id: 'T-P1-PLAN', planId: p1, ended: true })
  insertAssignment(db, { id: 'A-P1-PLAN', ticketId: 'T-P1-PLAN' })
  insertReport(db, {
    ticketId: 'T-P1-PLAN',
    assignmentId: 'A-P1-PLAN',
    data: {
      pr: 'https://github.com/org/repo/pull/999',
      deliverable: { kind: 'document', title: 'Planning Doc' },
    },
  })
  // Exec ticket 1: report overridden by curated sourceReportId
  insertTicket(db, { id: 'T-P1-1', planId: p1, role: 'coder', ended: true })
  insertAssignment(db, { id: 'A-P1-1', ticketId: 'T-P1-1' })
  const rP1_1 = insertReport(db, {
    ticketId: 'T-P1-1',
    assignmentId: 'A-P1-1',
    origin: 'role',
    data: { deliverable: { kind: 'report', title: 'Overridden Report', body: 'body' } },
    at: 20_000,
  })
  // Worker report on same role ticket should be suppressed
  insertReport(db, {
    ticketId: 'T-P1-1',
    assignmentId: 'A-P1-1-W',
    origin: 'worker',
    data: { pr: 'https://github.com/org/repo/pull/777' },
    at: 21_000,
  })
  // Exec ticket 2: PR matching curated PR via /files suffix + uppercase host
  insertTicket(db, { id: 'T-P1-2', planId: p1, ended: true })
  insertAssignment(db, { id: 'A-P1-2', ticketId: 'T-P1-2' })
  insertReport(db, {
    ticketId: 'T-P1-2',
    assignmentId: 'A-P1-2',
    data: { pr: 'HTTPS://GITHUB.COM/org/repo/pull/42/files' },
    at: 22_000,
  })
  // Exec ticket 3: untyped deliverable (only files/links) -> hidden because curated artifacts exist!
  insertTicket(db, { id: 'T-P1-3', planId: p1, ended: true })
  insertAssignment(db, { id: 'A-P1-3', ticketId: 'T-P1-3' })
  insertReport(db, {
    ticketId: 'T-P1-3',
    assignmentId: 'A-P1-3',
    data: {
      files: ['src/foo.ts'],
      deliverable: { title: 'Untyped Note', body: 'hidden when curated exists' },
    },
    at: 23_000,
  })
  // Exec ticket 4: typed document deliverable NOT overridden -> survives!
  insertTicket(db, { id: 'T-P1-4', planId: p1, ended: false })
  insertAssignment(db, { id: 'A-P1-4', ticketId: 'T-P1-4' })
  insertReport(db, {
    ticketId: 'T-P1-4',
    assignmentId: 'A-P1-4',
    data: { deliverable: { kind: 'document', title: 'Surviving Doc', body: 'visible' } },
    at: 24_000,
  })
  // Curated artifacts: 1 with sourceReportId, 2 sharing the same normalized PR (should merge to 1!)
  insertCuratedArtifact(db, {
    planId: p1,
    key: 'k-rep',
    title: 'Curated Report',
    sourceReportId: rP1_1,
    updatedAt: 30_000,
  })
  insertCuratedArtifact(db, {
    planId: p1,
    key: 'k-pr-a',
    title: 'Curated PR A',
    pr: 'https://github.com/org/repo/pull/42',
    updatedAt: 31_000,
  })
  insertCuratedArtifact(db, {
    planId: p1,
    key: 'k-pr-b',
    title: 'Curated PR B',
    pr: 'https://github.com/org/repo/pull/42/commits',
    updatedAt: 32_000,
  })
  setState(db, `plan_session_active:${p1}`, '1')
  db.prepare(
    'INSERT INTO attention_snooze (target_kind, target_id, snoozed_until, snoozed_by, created_at) VALUES (1, ?, ?, ?, ?)',
  ).run(String(p1), now + 60_000, 'alice', now)

  // Plan 2: No curated artifacts -> untyped deliverables visible + handoff reports (with/without PR) + rework PR inheritance + cross-ticket PR dedup
  const p2 = insertPlan(db, {
    slug: 'untyped-handoff-rework',
    bodyMarkdown: '   \n\t\r\n  ', // whitespace-only -> hasBodyMarkdown = false
    completionSummary: '  \t\n ', // whitespace-only -> hasCompletionSummary = false
    status: PLAN_STATUS_CODE.needs_attention,
    projectId: 'prj_beta',
    projectName: 'beta',
    updatedAt: 40_000,
  })
  // Ticket A: handoff without PR (ignored) + handoff with PR (kept as pr)
  insertTicket(db, { id: 'T-P2-HO1', planId: p2, ended: true })
  insertAssignment(db, { id: 'A-P2-HO1', ticketId: 'T-P2-HO1' })
  insertReport(db, {
    ticketId: 'T-P2-HO1',
    assignmentId: 'A-P2-HO1',
    data: { deliverable: { kind: 'handoff', title: 'Handoff no PR', body: 'skip me' } },
    at: 20_000,
  })
  insertTicket(db, { id: 'T-P2-HO2', planId: p2, ended: true })
  insertAssignment(db, { id: 'A-P2-HO2', ticketId: 'T-P2-HO2' })
  insertReport(db, {
    ticketId: 'T-P2-HO2',
    assignmentId: 'A-P2-HO2',
    data: {
      pr: 'https://github.com/org/repo/pull/100',
      deliverable: { kind: 'handoff', title: 'Handoff with PR' },
    },
    at: 21_000,
  })
  // Ticket B: normal ticket with rework -> newer report has no PR, inherits PR from earlier assignment
  insertTicket(db, { id: 'T-P2-RW', planId: p2, ended: true })
  insertAssignment(db, { id: 'A-P2-RW-1', ticketId: 'T-P2-RW', createdAt: 15_000 })
  insertAssignment(db, { id: 'A-P2-RW-2', ticketId: 'T-P2-RW', createdAt: 16_000 })
  insertReport(db, {
    ticketId: 'T-P2-RW',
    assignmentId: 'A-P2-RW-1',
    data: { pr: 'https://github.com/org/repo/pull/100/' }, // same PR as HO2 after normalization!
    at: 19_000,
  })
  insertReport(db, {
    ticketId: 'T-P2-RW',
    assignmentId: 'A-P2-RW-2',
    data: { deliverable: { title: 'Rework pass', body: 'addressed review' } },
    at: 22_000,
  })
  // Ticket C: untyped deliverable -> visible because Plan 2 has no curated artifacts
  insertTicket(db, { id: 'T-P2-UT', planId: p2, ended: false })
  insertAssignment(db, { id: 'A-P2-UT', ticketId: 'T-P2-UT' })
  insertReport(db, {
    ticketId: 'T-P2-UT',
    assignmentId: 'A-P2-UT',
    data: { files: ['README.md'] },
    at: 23_000,
  })
  // Review / system / handback / non-ready reports should all be excluded
  insertAssignment(db, { id: 'A-P2-REV', ticketId: 'T-P2-UT', role: 'review' })
  insertReport(db, {
    ticketId: 'T-P2-UT',
    assignmentId: 'A-P2-REV',
    data: { pr: 'https://github.com/org/repo/pull/888' },
    at: 24_000,
  })
  insertReport(db, {
    ticketId: 'T-P2-UT',
    assignmentId: 'A-handback-1',
    data: { pr: 'https://github.com/org/repo/pull/889' },
    at: 25_000,
  })
  insertReport(db, {
    ticketId: 'T-P2-UT',
    assignmentId: 'A-P2-UT',
    status: 'progress',
    data: { pr: 'https://github.com/org/repo/pull/890' },
    at: 26_000,
  })

  // Plan 3: Long-lived ticket with multiple deliverables + archived with completion_summary
  const p3 = insertPlan(db, {
    slug: 'long-lived-archived',
    bodyMarkdown: '# Long-lived Plan',
    completionSummary: 'All milestones completed.',
    status: PLAN_STATUS_CODE.archived,
    projectId: 'prj_alpha',
    projectName: 'alpha',
    updatedAt: 30_000,
    archivedAt: 35_000,
  })
  insertTicket(db, { id: 'T-P3-LL', planId: p3, longLived: true, ended: true })
  insertAssignment(db, { id: 'A-P3-1', ticketId: 'T-P3-LL', createdAt: 10_000 })
  insertAssignment(db, { id: 'A-P3-2', ticketId: 'T-P3-LL', createdAt: 11_000 })
  insertAssignment(db, { id: 'A-P3-3', ticketId: 'T-P3-LL', createdAt: 12_000 })
  insertReport(db, {
    ticketId: 'T-P3-LL',
    assignmentId: 'A-P3-1',
    data: { deliverable: { kind: 'document', title: 'Doc 1', body: 'v1' } },
    at: 20_000,
  })
  insertReport(db, {
    ticketId: 'T-P3-LL',
    assignmentId: 'A-P3-2',
    data: { deliverable: { kind: 'document', title: 'Doc 1', body: 'v1' } }, // exact content duplicate -> deduped
    at: 21_000,
  })
  insertReport(db, {
    ticketId: 'T-P3-LL',
    assignmentId: 'A-P3-3',
    data: {
      pr: 'https://github.com/org/repo/pull/301',
      deliverable: { kind: 'report', title: 'Final PR' },
    },
    at: 22_000,
  })

  // Verify exact parity for all plans (includeArchived: true)
  const listedAll = listPlans(ctx, { includeArchived: true })
  assert.equal(listedAll.length, 3)
  // Verify ordering: needs_attention (3) -> executing (2) -> archived (6)
  assert.deepEqual(
    listedAll.map((p) => p.slug),
    ['untyped-handoff-rework', 'curated-and-dedup', 'long-lived-archived'],
  )

  for (const summary of listedAll) {
    const detail = getPlanDetail(ctx, summary.id)
    assert.ok(detail, `detail should exist for plan ${summary.id}`)
    assert.deepEqual(summary, summaryOnly(detail), `PlanSummaryView mismatch for ${summary.slug}`)
    assert.equal(
      summary.artifactCount,
      detail.artifacts.length,
      `artifactCount mismatch vs detail.artifacts.length for ${summary.slug}`,
    )
  }

  // Verify filter combinations
  assert.deepEqual(
    listPlans(ctx).map((p) => p.slug),
    ['untyped-handoff-rework', 'curated-and-dedup'],
  )
  assert.deepEqual(
    listPlans(ctx, { projectId: 'prj_alpha', includeArchived: true }).map((p) => p.slug),
    ['curated-and-dedup', 'long-lived-archived'],
  )
  assert.deepEqual(
    listPlans(ctx, { project: 'beta' }).map((p) => p.slug),
    ['untyped-handoff-rework'],
  )
  assert.deepEqual(
    listPlans(ctx, { status: 'archived' }).map((p) => p.slug),
    ['long-lived-archived'],
  )

  // Verify listPlanSummaryRows presence flags directly on whitespace-only vs non-empty
  const summaryRows = listPlanSummaryRows(db, {})
  const rowBySlug = new Map(summaryRows.map((r) => [r.slug, r]))
  assert.equal(rowBySlug.get('curated-and-dedup')?.hasBodyMarkdown, true)
  assert.equal(rowBySlug.get('curated-and-dedup')?.hasCompletionSummary, false)
  assert.equal(rowBySlug.get('untyped-handoff-rework')?.hasBodyMarkdown, false)
  assert.equal(rowBySlug.get('untyped-handoff-rework')?.hasCompletionSummary, false)
  assert.equal(rowBySlug.get('long-lived-archived')?.hasBodyMarkdown, true)
  assert.equal(rowBySlug.get('long-lived-archived')?.hasCompletionSummary, true)
})

test('listPlans does not project body_markdown, completion_summary, or plan_artifact.body and executes constant O(1) queries from 10 to 100 plans', () => {
  function seedWorkspace(planCount: number): { db: Db; now: number } {
    const db = openStore(':memory:')
    const now = 1_700_000_000_000
    const bigBody = '# Plan\n' + 'x'.repeat(20_000)
    db.exec('BEGIN')
    for (let i = 1; i <= planCount; i++) {
      const status = i % 2 === 0 ? PLAN_STATUS_CODE.archived : PLAN_STATUS_CODE.executing
      const planId = insertPlan(db, {
        slug: `plan-${i}`,
        bodyMarkdown: bigBody,
        completionSummary:
          status === PLAN_STATUS_CODE.archived ? 'Summary ' + 'y'.repeat(5_000) : null,
        status,
        updatedAt: now - i * 100,
        archivedAt: status === PLAN_STATUS_CODE.archived ? now - i * 50 : null,
      })
      const tid = `T-${i}-1`
      insertTicket(db, {
        id: tid,
        planId,
        role: 'coder',
        ended: status === PLAN_STATUS_CODE.archived,
      })
      db.prepare(
        'INSERT INTO plan_step (plan_id, step_key, sort_order, title, description, role, ticket_id) VALUES (?, ?, 0, ?, ?, ?, ?)',
      ).run(planId, 's1', 'Step 1', 'Desc', 'coder', tid)
      const aid = `A-${tid}`
      insertAssignment(db, { id: aid, ticketId: tid, status: 'ended' })
      insertReport(db, {
        ticketId: tid,
        assignmentId: aid,
        origin: 'role',
        data: {
          pr: `https://github.com/org/repo/pull/${i}`,
          deliverable: { kind: 'report', title: `R${i}` },
        },
      })
      insertCuratedArtifact(db, {
        planId,
        key: `art-${i}`,
        body: 'z'.repeat(10_000),
        pr: `https://github.com/org/repo/pull/${i}`,
      })
    }
    db.exec('COMMIT')
    return { db, now }
  }

  const small = seedWorkspace(10)
  const large = seedWorkspace(100)

  const smallRun = captureSql(small.db, () =>
    listPlans({ db: small.db, now: () => small.now }, { includeArchived: true }),
  )
  const largeRun = captureSql(large.db, () =>
    listPlans({ db: large.db, now: () => large.now }, { includeArchived: true }),
  )

  assert.equal(smallRun.result.length, 10)
  assert.equal(largeRun.result.length, 100)

  // Assert zero text-blob projections across every SQL statement executed by listPlans
  for (const sql of largeRun.sqls) {
    assert.ok(!/SELECT\s+\*\s+FROM\s+plan\b/i.test(sql), `unexpected SELECT * FROM plan: ${sql}`)
    assert.ok(
      !/SELECT\s+\*\s+FROM\s+plan_artifact\b/i.test(sql),
      `unexpected SELECT * FROM plan_artifact: ${sql}`,
    )
    if (/FROM\s+plan\b/i.test(sql)) {
      // Ensure body_markdown and completion_summary are never projected as bare columns
      assert.ok(
        !/,\s*body_markdown\s*(,|\bFROM\b)/i.test(sql),
        `bare body_markdown column selected: ${sql}`,
      )
      assert.ok(
        !/,\s*completion_summary\s*(,|\bFROM\b)/i.test(sql),
        `bare completion_summary column selected: ${sql}`,
      )
    }
    if (/FROM\s+plan_artifact\b/i.test(sql)) {
      assert.ok(!/\bbody\b/i.test(sql), `plan_artifact.body should not be queried: ${sql}`)
    }
    if (/FROM\s+report\b/i.test(sql)) {
      assert.ok(!/,\s*r\.data\s*(,|\bFROM\b)/i.test(sql), `bare r.data column selected: ${sql}`)
      assert.ok(
        !/,\s*t\.placement\s*(,|\bFROM\b)/i.test(sql),
        `bare t.placement column selected: ${sql}`,
      )
      assert.ok(
        !/,\s*t\.mandate\s*(,|\bFROM\b)/i.test(sql),
        `bare t.mandate column selected: ${sql}`,
      )
      assert.ok(
        !/SELECT\s+id,\s*status,\s*data\s+FROM\s+report\b/i.test(sql),
        `unexpected full-body fallback query when no metadata collisions exist: ${sql}`,
      )
    }
  }

  // Assert constant O(1) query counts between 10 and 100 plans
  const artifactQueriesSmall = smallRun.sqls.filter((s) =>
    /\bFROM\s+(plan_artifact|report)\b/i.test(s),
  ).length
  const artifactQueriesLarge = largeRun.sqls.filter((s) =>
    /\bFROM\s+(plan_artifact|report)\b/i.test(s),
  ).length
  assert.equal(
    artifactQueriesSmall,
    artifactQueriesLarge,
    'artifact/report query count must be constant regardless of plan count',
  )
  assert.ok(
    artifactQueriesLarge <= 4,
    `expected bounded batched artifact/report queries, got ${artifactQueriesLarge}`,
  )
  assert.equal(
    smallRun.sqls.length,
    largeRun.sqls.length,
    `total listPlans query count must be constant between 10 (${smallRun.sqls.length}) and 100 (${largeRun.sqls.length}) plans`,
  )
})

test('listDeliverableCountReportRowsForTickets omits deliverable.body and summary strings and projects scalar hasRole/longLived flags', () => {
  const db = openStore(':memory:')
  const planId = insertPlan(db, { slug: 'compact-projection' })

  const secretBody = 'UNIQUE_DELIVERABLE_BODY_SENTINEL_' + 'b'.repeat(4096)
  const secretSummary = 'UNIQUE_SUMMARY_SENTINEL_' + 's'.repeat(4096)

  insertTicket(db, { id: 'T-ROLE-LL', planId, role: 'coder', longLived: true })
  insertAssignment(db, { id: 'A-1', ticketId: 'T-ROLE-LL' })
  insertReport(db, {
    ticketId: 'T-ROLE-LL',
    assignmentId: 'A-1',
    origin: 'role',
    data: {
      summary: secretSummary,
      files: ['src/a.ts'],
      deliverable: {
        kind: 'document',
        title: 'Spec',
        body: secretBody,
        links: ['https://example.com/spec'],
      },
    },
    at: 20_000,
  })

  // Malformed placement/mandate JSON and empty role should safely evaluate to false
  db.prepare(
    `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, created_at)
     VALUES (?, ?, ?, ?, '[]', NULL, NULL, ?, ?, ?)`,
  ).run('T-MALFORMED', 'T-MALFORMED', '{not-json', '{"source":"cli"}', '{bad-json', planId, 15_000)
  insertAssignment(db, { id: 'A-2', ticketId: 'T-MALFORMED' })
  insertReport(db, {
    ticketId: 'T-MALFORMED',
    assignmentId: 'A-2',
    data: {
      summary: secretSummary,
      deliverable: { kind: 'report', title: 'Whitespace Body', body: '   \n\t  ' },
    },
    at: 21_000,
  })

  const rows = listDeliverableCountReportRowsForTickets(db, ['T-ROLE-LL', 'T-MALFORMED'])
  assert.equal(rows.length, 2)

  const byTicket = new Map(rows.map((r) => [r.ticketId, r]))
  const roleLlRow = byTicket.get('T-ROLE-LL')
  const malformedRow = byTicket.get('T-MALFORMED')
  assert.ok(roleLlRow)
  assert.ok(malformedRow)

  assert.equal(roleLlRow.hasRole, true)
  assert.equal(roleLlRow.longLived, true)
  assert.equal(malformedRow.hasRole, false)
  assert.equal(malformedRow.longLived, false)

  for (const row of rows) {
    assert.ok(!row.data.includes(secretBody), 'deliverable.body must be omitted from compact row')
    assert.ok(!row.data.includes(secretSummary), 'summary must be omitted from compact row')
    assert.equal('placement' in row, false, 'raw placement blob must not be returned')
    assert.equal('mandate' in row, false, 'raw mandate blob must not be returned')
  }

  const parsedRoleLl = JSON.parse(roleLlRow.data) as {
    summary?: unknown
    hasSummary?: boolean
    deliverable?: { body?: unknown; hasBody?: boolean; title?: string; kind?: string }
  }
  assert.equal(parsedRoleLl.summary, undefined)
  assert.equal(parsedRoleLl.hasSummary, true)
  assert.equal(parsedRoleLl.deliverable?.body, undefined)
  assert.equal(parsedRoleLl.deliverable?.hasBody, true)
  assert.equal(parsedRoleLl.deliverable?.title, 'Spec')
  assert.equal(parsedRoleLl.deliverable?.kind, 'document')

  const parsedMalformed = JSON.parse(malformedRow.data) as {
    deliverable?: { body?: unknown; hasBody?: boolean }
  }
  assert.equal(parsedMalformed.deliverable?.body, undefined)
  assert.equal(parsedMalformed.deliverable?.hasBody, false)
})

test('listPlans and countPlanExecutionArtifactsFromBatch lazily resolve colliding non-PR deliverable bodies on long-lived tickets and skip body fetches when no collision exists', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const ctx = { db, now: () => now }

  // Plan A: long-lived ticket with colliding metadata:
  // - 2 reports with identical trimmed body -> deduped to 1
  // - 1 report with same title/links/files but different body -> kept (total 2 for this title)
  // - 1 report with same title but whitespace-only body (hasBody: false) -> distinct (total 3)
  // - 1 report with unique title + body -> never fetched in collision lookup (total 4)
  const planColliding = insertPlan(db, {
    slug: 'colliding-long-lived',
    bodyMarkdown: '',
    status: PLAN_STATUS_CODE.executing,
    updatedAt: 50_000,
  })
  insertTicket(db, { id: 'T-LL-COL', planId: planColliding, longLived: true })
  for (let i = 1; i <= 5; i++) {
    insertAssignment(db, { id: `A-COL-${i}`, ticketId: 'T-LL-COL', createdAt: 10_000 + i })
  }
  const rSame1 = insertReport(db, {
    ticketId: 'T-LL-COL',
    assignmentId: 'A-COL-1',
    data: { deliverable: { kind: 'document', title: 'Weekly Update', body: '  Body Alpha  ' } },
    at: 20_001,
  })
  const rSame2 = insertReport(db, {
    ticketId: 'T-LL-COL',
    assignmentId: 'A-COL-2',
    data: { deliverable: { kind: 'document', title: 'Weekly Update', body: 'Body Alpha' } },
    at: 20_002,
  })
  const rDiff = insertReport(db, {
    ticketId: 'T-LL-COL',
    assignmentId: 'A-COL-3',
    data: { deliverable: { kind: 'document', title: 'Weekly Update', body: 'Body Beta' } },
    at: 20_003,
  })
  insertReport(db, {
    ticketId: 'T-LL-COL',
    assignmentId: 'A-COL-4',
    data: { deliverable: { kind: 'document', title: 'Weekly Update', body: '   \n  ' } },
    at: 20_004,
  })
  insertReport(db, {
    ticketId: 'T-LL-COL',
    assignmentId: 'A-COL-5',
    data: { deliverable: { kind: 'document', title: 'Unique Report', body: 'Unique Body' } },
    at: 20_005,
  })

  const collidingRun = captureSql(db, () => listPlans(ctx))
  assert.equal(collidingRun.result.length, 1)
  const detail = getPlanDetail(ctx, planColliding)
  assert.ok(detail)
  assert.equal(collidingRun.result[0].artifactCount, detail.artifacts.length)
  assert.equal(collidingRun.result[0].artifactCount, 4)

  // Exactly one targeted fallback batch query for the 3 colliding report IDs
  const fallbackSqls = collidingRun.sqls.filter((s) =>
    /SELECT\s+id,\s*status,\s*data\s+FROM\s+report\s+WHERE\s+id\s+IN\s*\(/i.test(s),
  )
  assert.equal(fallbackSqls.length, 1, 'expected exactly one batched collision body lookup')
  // Verify the placeholder count matches only the 3 colliding report IDs (rSame1, rSame2, rDiff)
  const inMatch = fallbackSqls[0].match(/WHERE\s+id\s+IN\s*\(([^)]+)\)/i)
  assert.ok(inMatch)
  assert.equal(
    inMatch[1].split(',').length,
    3,
    `expected 3 colliding IDs (${rSame1}, ${rSame2}, ${rDiff})`,
  )

  // Also verify direct countPlanExecutionArtifactsFromBatch({ db }) resolves collisions when
  // extractDeliverableCountItemsByTicket was called without db
  const compactRows = listDeliverableCountReportRowsForTickets(db, ['T-LL-COL'])
  const unresolvedByTicket = extractDeliverableCountItemsByTicket(compactRows)
  const directCountRun = captureSql(db, () =>
    countPlanExecutionArtifactsFromBatch([], ['T-LL-COL'], unresolvedByTicket, { db }),
  )
  assert.equal(directCountRun.result, 4)
  assert.equal(
    directCountRun.sqls.filter((s) =>
      /SELECT\s+id,\s*status,\s*data\s+FROM\s+report\s+WHERE\s+id\s+IN\s*\(/i.test(s),
    ).length,
    1,
  )

  // Plan B (separate DB): long-lived ticket with distinct titles and bodies -> zero fallback queries
  const dbNoCol = openStore(':memory:')
  const pNoCol = insertPlan(dbNoCol, { slug: 'non-colliding-long-lived', bodyMarkdown: '' })
  insertTicket(dbNoCol, { id: 'T-LL-NOCOL', planId: pNoCol, longLived: true })
  insertAssignment(dbNoCol, { id: 'A-NC-1', ticketId: 'T-LL-NOCOL' })
  insertAssignment(dbNoCol, { id: 'A-NC-2', ticketId: 'T-LL-NOCOL' })
  insertReport(dbNoCol, {
    ticketId: 'T-LL-NOCOL',
    assignmentId: 'A-NC-1',
    data: { deliverable: { kind: 'document', title: 'Part 1', body: 'x'.repeat(10_000) } },
    at: 20_001,
  })
  insertReport(dbNoCol, {
    ticketId: 'T-LL-NOCOL',
    assignmentId: 'A-NC-2',
    data: { deliverable: { kind: 'document', title: 'Part 2', body: 'y'.repeat(10_000) } },
    at: 20_002,
  })

  const noColRun = captureSql(dbNoCol, () => listPlans({ db: dbNoCol, now: () => now }))
  assert.equal(noColRun.result[0].artifactCount, 2)
  assert.equal(
    noColRun.sqls.filter((s) =>
      /SELECT\s+id,\s*status,\s*data\s+FROM\s+report\s+WHERE\s+id\s+IN\s*\(/i.test(s),
    ).length,
    0,
    'must not fetch full report bodies when no metadata collisions exist',
  )
})

test('listPlans matches getPlanDetail for Unicode, \\v, and \\f whitespace in deliverable.body', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const ctx = { db, now: () => now }

  // Plan 1: reports with ONLY Unicode / \v / \f whitespace in deliverable.body (no title/links/files/pr)
  const planBodyOnly = insertPlan(db, {
    slug: 'unicode-whitespace-body-only',
    bodyMarkdown: '',
    status: PLAN_STATUS_CODE.executing,
    updatedAt: 50_000,
  })
  insertTicket(db, { id: 'T-WS-1', planId: planBodyOnly })
  insertAssignment(db, { id: 'A-WS-1', ticketId: 'T-WS-1' })
  insertReport(db, {
    ticketId: 'T-WS-1',
    assignmentId: 'A-WS-1',
    data: {
      summary: '\u3000\v\f\u00a0\u2028\u2029\ufeff',
      deliverable: { kind: 'document', body: '\u3000' },
    },
    at: 20_001,
  })
  insertTicket(db, { id: 'T-WS-2', planId: planBodyOnly })
  insertAssignment(db, { id: 'A-WS-2', ticketId: 'T-WS-2' })
  insertReport(db, {
    ticketId: 'T-WS-2',
    assignmentId: 'A-WS-2',
    data: {
      deliverable: {
        kind: 'document',
        body: '\v\f\u00a0\u1680\u2000\u200a\u2028\u2029\u202f\u205f\u3000\ufeff',
      },
    },
    at: 20_002,
  })

  // Verify SQL compact projection sets hasBody/hasSummary to false for Unicode / \v / \f whitespace
  const compactWsRows = listDeliverableCountReportRowsForTickets(db, ['T-WS-1', 'T-WS-2'])
  assert.equal(compactWsRows.length, 2)
  for (const row of compactWsRows) {
    const parsed = JSON.parse(row.data) as {
      hasSummary?: boolean
      deliverable?: { hasBody?: boolean }
    }
    assert.equal(parsed.hasSummary, false)
    assert.equal(parsed.deliverable?.hasBody, false)
  }

  // Plan 2: longLived ticket with identical title — empty body vs \u3000 vs \v\f\u00a0\u2028\u2029\ufeff
  const planLlEmptyVsUnicode = insertPlan(db, {
    slug: 'long-lived-unicode-ws-dedup',
    bodyMarkdown: '',
    status: PLAN_STATUS_CODE.executing,
    updatedAt: 49_000,
  })
  insertTicket(db, { id: 'T-WS-LL1', planId: planLlEmptyVsUnicode, longLived: true })
  for (let i = 1; i <= 3; i++) {
    insertAssignment(db, { id: `A-WS-LL1-${i}`, ticketId: 'T-WS-LL1', createdAt: 10_000 + i })
  }
  insertReport(db, {
    ticketId: 'T-WS-LL1',
    assignmentId: 'A-WS-LL1-1',
    data: { deliverable: { kind: 'document', title: 'Same Title', body: '' } },
    at: 21_001,
  })
  insertReport(db, {
    ticketId: 'T-WS-LL1',
    assignmentId: 'A-WS-LL1-2',
    data: { deliverable: { kind: 'document', title: 'Same Title', body: '\u3000' } },
    at: 21_002,
  })
  insertReport(db, {
    ticketId: 'T-WS-LL1',
    assignmentId: 'A-WS-LL1-3',
    data: {
      deliverable: { kind: 'document', title: 'Same Title', body: '\v\f\u00a0\u2028\u2029\ufeff' },
    },
    at: 21_003,
  })

  // Plan 3: longLived ticket with empty body, \u3000 body, and two distinct non-empty bodies
  // triggering resolveCollidingDeliverableCountBodyDigests
  const planLlWithCollision = insertPlan(db, {
    slug: 'long-lived-unicode-ws-with-collision',
    bodyMarkdown: '',
    status: PLAN_STATUS_CODE.executing,
    updatedAt: 48_000,
  })
  insertTicket(db, { id: 'T-WS-LL2', planId: planLlWithCollision, longLived: true })
  for (let i = 1; i <= 4; i++) {
    insertAssignment(db, { id: `A-WS-LL2-${i}`, ticketId: 'T-WS-LL2', createdAt: 10_000 + i })
  }
  insertReport(db, {
    ticketId: 'T-WS-LL2',
    assignmentId: 'A-WS-LL2-1',
    data: { deliverable: { kind: 'document', title: 'Shared Title', body: '' } },
    at: 22_001,
  })
  insertReport(db, {
    ticketId: 'T-WS-LL2',
    assignmentId: 'A-WS-LL2-2',
    data: { deliverable: { kind: 'document', title: 'Shared Title', body: '\u3000' } },
    at: 22_002,
  })
  insertReport(db, {
    ticketId: 'T-WS-LL2',
    assignmentId: 'A-WS-LL2-3',
    data: { deliverable: { kind: 'document', title: 'Shared Title', body: 'Real body A' } },
    at: 22_003,
  })
  insertReport(db, {
    ticketId: 'T-WS-LL2',
    assignmentId: 'A-WS-LL2-4',
    data: { deliverable: { kind: 'document', title: 'Shared Title', body: 'Real body B' } },
    at: 22_004,
  })

  const listed = listPlans(ctx)
  assert.equal(listed.length, 3)
  const bySlug = new Map(listed.map((p) => [p.slug, p]))

  for (const summary of listed) {
    const detail = getPlanDetail(ctx, summary.id)
    assert.ok(detail)
    assert.equal(
      summary.artifactCount,
      detail.artifacts.length,
      `artifactCount mismatch vs getPlanDetail for ${summary.slug}`,
    )
  }

  assert.equal(bySlug.get('unicode-whitespace-body-only')?.artifactCount, 0)
  assert.equal(bySlug.get('long-lived-unicode-ws-dedup')?.artifactCount, 1)
  assert.equal(bySlug.get('long-lived-unicode-ws-with-collision')?.artifactCount, 3)
})

test('non-longLived ticket PR-fallback on compact rows clears non-PR metadata fields and deduplicates PRs without body fetches', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const ctx = { db, now: () => now }

  const planId = insertPlan(db, {
    slug: 'compact-pr-fallback',
    bodyMarkdown: '',
    status: PLAN_STATUS_CODE.executing,
    updatedAt: 50_000,
  })

  // Ticket 1 (non-longLived): earlier report has PR, newer report has non-PR body/title
  insertTicket(db, { id: 'T-PR-FB-1', planId, longLived: false })
  insertAssignment(db, { id: 'A-PR-FB-1', ticketId: 'T-PR-FB-1', createdAt: 10_000 })
  insertAssignment(db, { id: 'A-PR-FB-2', ticketId: 'T-PR-FB-1', createdAt: 11_000 })
  insertReport(db, {
    ticketId: 'T-PR-FB-1',
    assignmentId: 'A-PR-FB-1',
    data: {
      pr: 'https://github.com/org/repo/pull/555',
      deliverable: { kind: 'report', title: 'Initial PR', body: 'x'.repeat(2048) },
    },
    at: 20_001,
  })
  insertReport(db, {
    ticketId: 'T-PR-FB-1',
    assignmentId: 'A-PR-FB-2',
    data: {
      deliverable: { title: 'Rework pass', body: 'y'.repeat(2048) },
    },
    at: 20_002,
  })

  // Ticket 2 (non-longLived): reports the same PR with /files suffix -> should dedupe to 1 artifact
  insertTicket(db, { id: 'T-PR-FB-2', planId, longLived: false })
  insertAssignment(db, { id: 'A-PR-FB-3', ticketId: 'T-PR-FB-2', createdAt: 12_000 })
  insertReport(db, {
    ticketId: 'T-PR-FB-2',
    assignmentId: 'A-PR-FB-3',
    data: {
      pr: 'HTTPS://GITHUB.COM/org/repo/pull/555/files',
    },
    at: 20_003,
  })

  const compactRows = listDeliverableCountReportRowsForTickets(db, ['T-PR-FB-1'])
  assert.equal(compactRows.length, 2)
  const itemsByTicket = extractDeliverableCountItemsByTicket(compactRows, { db })
  const fbItems = itemsByTicket.get('T-PR-FB-1')
  assert.ok(fbItems)
  assert.equal(fbItems.length, 1)
  assert.equal(fbItems[0].pr, 'https://github.com/org/repo/pull/555')
  assert.equal(fbItems[0].kind, 'pr')
  assert.equal(fbItems[0].hasBody, undefined)
  assert.equal(fbItems[0].metaKey, undefined)
  assert.equal(fbItems[0].bodyDigest, undefined)
  assert.equal(fbItems[0].contentKey, undefined)

  const run = captureSql(db, () => listPlans(ctx))
  const detail = getPlanDetail(ctx, planId)
  assert.ok(detail)
  assert.equal(run.result.length, 1)
  assert.equal(run.result[0].artifactCount, detail.artifacts.length)
  assert.equal(run.result[0].artifactCount, 1)
  assert.equal(
    run.sqls.filter((s) =>
      /SELECT\s+id,\s*status,\s*data\s+FROM\s+report\s+WHERE\s+id\s+IN\s*\(/i.test(s),
    ).length,
    0,
    'PR-fallback on compact rows must not trigger full-body fallback queries',
  )
})
