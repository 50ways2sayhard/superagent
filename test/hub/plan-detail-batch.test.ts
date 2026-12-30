// Regression tests and benchmark for:
// - Batch preloading in getPlanDetail() and ticketsByIds() (O(1) bounded queries, zero full-table
//   scans of `assignment`, single-pass curated/execution artifact and phase loading)
// - Ticket-scoped listAssignmentSessionMap() / aggregateTicketUsage() / usageSummaryByTicket()
// - Lightweight getPlanOwner() authorization in POST /api/v1/plans/message and POST /api/v1/instruct
import assert from 'node:assert/strict'
import { performance } from 'node:perf_hooks'
import { test } from 'node:test'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import {
  acceptPlan,
  getPlanDetail,
  listPlans,
  notePlanStatus,
  PLAN_STATUS_CODE,
  planContextItemsForTicket,
  resolvePlanId,
} from '../../src/hub/orchestration/plans/plans.ts'
import { listLatestNonProgressReportsForTickets } from '../../src/hub/repos/assignments.ts'
import { ticket, ticketsByIds } from '../../src/hub/inspect/views.ts'
import { usage, usageSummaryByTicket } from '../../src/hub/inspect/usage.ts'
import { getPlanById, getPlanOwner, upsertPlanArtifact } from '../../src/hub/repos/plans.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import { planRoutes } from '../../src/api/routes/plans.ts'
import { conversationRoutes } from '../../src/api/routes/conversation.ts'
import type { ClientApiDeps } from '../../src/api/routes/types.ts'
import type { User } from '../../src/hub/store/users.ts'

interface CapturedSql {
  sql: string
  params: unknown[]
}

function captureSql<T>(db: Db, fn: () => T): { result: T; queries: CapturedSql[] } {
  const queries: CapturedSql[] = []
  const origPrepare = db.prepare.bind(db)
  const wrapped = ((sql: string) => {
    const stmt = origPrepare(sql)
    const origAll = stmt.all.bind(stmt)
    const origGet = stmt.get.bind(stmt)
    const origRun = stmt.run.bind(stmt)
    stmt.all = ((...params: unknown[]) => {
      queries.push({ sql, params })
      return origAll(...(params as Parameters<typeof origAll>))
    }) as typeof stmt.all
    stmt.get = ((...params: unknown[]) => {
      queries.push({ sql, params })
      return origGet(...(params as Parameters<typeof origGet>))
    }) as typeof stmt.get
    stmt.run = ((...params: unknown[]) => {
      queries.push({ sql, params })
      return origRun(...(params as Parameters<typeof origRun>))
    }) as typeof stmt.run
    return stmt
  }) as Db['prepare']
  db.prepare = wrapped
  try {
    const result = fn()
    return { result, queries }
  } finally {
    db.prepare = origPrepare
  }
}

function explainQueryPlan(db: Db, sql: string, params: unknown[]): string[] {
  const rows = db
    .prepare(`EXPLAIN QUERY PLAN ${sql}`)
    .all(...(params as Parameters<ReturnType<Db['prepare']>['all']>)) as unknown as {
    detail: string
  }[]
  return rows.map((r) => r.detail)
}

function assertNoFullAssignmentScan(db: Db, queries: CapturedSql[], label: string): void {
  for (const q of queries) {
    if (!/\bassignment\b/i.test(q.sql)) continue
    const plan = explainQueryPlan(db, q.sql, q.params)
    for (const line of plan) {
      assert.ok(
        !/\bSCAN\s+assignment\b/i.test(line),
        `${label}: full-table SCAN on assignment detected:\n  SQL: ${q.sql}\n  PLAN: ${plan.join(' | ')}`,
      )
    }
  }
}

function seedBenchmarkDb(
  planTicketCount: number,
  historicalAssignmentCount: number,
): { db: Db; planId: number; planTicketIds: string[]; now: number } {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000

  db.exec('BEGIN')

  // Seed historical non-plan tickets + assignments (e.g., 2,000 assignments)
  const insertTicketStmt = db.prepare(
    `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, plan_step_id, created_at)
     VALUES (?, ?, ?, ?, '[]', ?, NULL, ?, ?, ?, ?)`,
  )
  const insertAssignStmt = db.prepare(
    `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, created_at)
     VALUES (?, ?, ?, 'work', 'do work', '[]', ?, 1, 1, ?)`,
  )
  const insertJournalStmt = db.prepare(
    'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
  )
  const insertReportStmt = db.prepare(
    'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
  )
  const insertActivityStmt = db.prepare(
    'INSERT INTO activity (ticket_id, assignment_id, kind, text, at) VALUES (?, ?, ?, ?, ?)',
  )

  const histTicketCount = Math.max(1, Math.floor(historicalAssignmentCount / 2))
  for (let i = 0; i < histTicketCount; i++) {
    const tid = `HIST-${i}`
    insertTicketStmt.run(
      tid,
      `hist-${i}`,
      JSON.stringify({ triggerId: `tr-${tid}` }),
      JSON.stringify({ source: 'cli', thread: `cli:${tid}` }),
      JSON.stringify({ reason: 'done' }),
      JSON.stringify({
        capability: 'default',
        dataClass: 'internal',
        initiator: 'alice',
        source: 'cli',
      }),
      null,
      null,
      10_000 + i,
    )
  }
  for (let i = 0; i < historicalAssignmentCount; i++) {
    const tid = `HIST-${i % histTicketCount}`
    const aid = `A-HIST-${i}`
    insertAssignStmt.run(aid, tid, 'ended', `sess-hist-${i}`, 20_000 + i)
    insertJournalStmt.run(
      20_000 + i,
      'assignment.ended',
      tid,
      aid,
      JSON.stringify({
        durationMs: 1_000,
        usage: { inputTokens: 200, outputTokens: 100, costUsd: 0.005, cumulative: true },
      }),
    )
  }

  // Seed target plan
  const planId = Number(
    db
      .prepare(
        `INSERT INTO plan (
           slug, title, summary, body_markdown, status, project_id, project_name,
           author_role, orchestrator_role, initiator, version, sync_to_project_file,
           created_at, updated_at
         ) VALUES (?, ?, ?, ?, ?, NULL, NULL, 'architect', 'architect', 'alice', 1, 0, ?, ?)`,
      )
      .run(
        `perf-plan-${planTicketCount}`,
        `Perf Plan (${planTicketCount} tickets)`,
        'Benchmark plan',
        '# Plan Body\nDetails here.',
        PLAN_STATUS_CODE.executing,
        100_000,
        105_000,
      ).lastInsertRowid,
  )

  const insertStepStmt = db.prepare(
    'INSERT INTO plan_step (plan_id, step_key, sort_order, title, description, role, ticket_id) VALUES (?, ?, ?, ?, ?, ?, ?)',
  )
  const insertDepStmt = db.prepare(
    'INSERT INTO plan_step_dep (step_id, depends_on_step_id) VALUES (?, ?)',
  )

  const planTicketIds: string[] = []
  let prevStepId: number | undefined
  for (let i = 0; i < planTicketCount; i++) {
    const tid = `PT-${String(i + 1).padStart(3, '0')}`
    planTicketIds.push(tid)
    const ended = i % 3 === 0 ? JSON.stringify({ reason: 'done' }) : null
    const stepId = Number(
      insertStepStmt.run(
        planId,
        `s${i + 1}`,
        i,
        `Step ${i + 1}`,
        `Description for step ${i + 1}`,
        i % 2 === 0 ? 'coder' : 'reviewer',
        tid,
      ).lastInsertRowid,
    )
    if (prevStepId !== undefined && i % 5 === 0) {
      insertDepStmt.run(stepId, prevStepId)
    }
    prevStepId = stepId
    insertTicketStmt.run(
      tid,
      `step-${i + 1}`,
      JSON.stringify({ triggerId: `tr-${tid}` }),
      JSON.stringify({ source: 'cli', thread: `cli:${tid}` }),
      ended,
      JSON.stringify({
        capability: 'default',
        dataClass: 'internal',
        initiator: 'alice',
        source: 'cli',
        role: i % 2 === 0 ? 'coder' : 'reviewer',
        planId,
        planStepId: stepId,
      }),
      planId,
      stepId,
      110_000 + i * 10,
    )
    setState(db, `ticket_title:${tid}`, `Plan Ticket ${i + 1}`)
    if (i % 7 === 0 && !ended) {
      setState(db, `ticket_backlog:${tid}`, '1')
    }
    const aid1 = `A-${tid}-1`
    const aid2 = `A-${tid}-2`
    const sessRef = `sess-${tid}`
    insertAssignStmt.run(aid1, tid, 'ended', sessRef, 120_000 + i * 10)
    insertAssignStmt.run(
      aid2,
      tid,
      ended ? 'ended' : i % 4 === 1 ? 'running' : 'ended',
      sessRef,
      125_000 + i * 10,
    )
    insertJournalStmt.run(
      121_000 + i * 10,
      'assignment.started',
      tid,
      aid2,
      JSON.stringify({ assignee: { profile: 'local-claude', agent: 'claude-code' } }),
    )
    insertJournalStmt.run(
      122_000 + i * 10,
      'assignment.ended',
      tid,
      aid1,
      JSON.stringify({
        durationMs: 1_500,
        usage: { inputTokens: 1_000 + i, outputTokens: 400, costUsd: 0.02, cumulative: true },
      }),
    )
    insertJournalStmt.run(
      126_000 + i * 10,
      'assignment.ended',
      tid,
      aid2,
      JSON.stringify({
        durationMs: 2_000,
        usage: { inputTokens: 1_800 + i, outputTokens: 700, costUsd: 0.035, cumulative: true },
      }),
    )
    const reportId = Number(
      insertReportStmt.run(
        tid,
        aid2,
        'ready',
        JSON.stringify({
          summary: `Completed step ${i + 1}`,
          ...(i % 4 === 0 ? { pr: `https://github.com/org/repo/pull/${1000 + i}` } : {}),
          deliverable: { kind: 'report', title: `Report ${i + 1}`, body: `Body ${i + 1}` },
        }),
        127_000 + i * 10,
        'role',
      ).lastInsertRowid,
    )
    if (i === 0) {
      db.prepare(
        `INSERT INTO plan_artifact (
           plan_id, key, kind, title, body, pr, file_path, links_json,
           source_ticket_id, source_report_id, role, created_at, updated_at
         ) VALUES (?, 'curated-1', 'document', 'Curated Doc', 'Curated body', ?, NULL, '[]', ?, ?, 'coder', ?, ?)`,
      ).run(planId, `https://github.com/org/repo/pull/${1000 + i}`, tid, reportId, 128_000, 128_000)
    }
    insertActivityStmt.run(tid, aid2, 'text', `Working on step ${i + 1}`, 124_000 + i * 10)
  }

  db.exec('COMMIT')
  return { db, planId, planTicketIds, now }
}

test('ticketsByIds() and getPlanDetail() produce exact parity with per-ticket ticket() and listPlans()', () => {
  const { db, planId, planTicketIds, now } = seedBenchmarkDb(12, 100)
  try {
    const ctx = { db, now: () => now, projects: [], roles: [] }

    // 1. ticketsByIds matches single-ticket ticket() byte-for-byte in caller order
    const subsetIds = [planTicketIds[5], planTicketIds[0], 'NON_EXISTENT', planTicketIds[11]]
    const batched = ticketsByIds(ctx, subsetIds)
    const singles = subsetIds.map((id) => ticket(ctx, id)).filter((v) => v !== undefined)
    assert.deepStrictEqual(batched, singles)

    // Empty input returns [] with 0 queries
    const emptyRun = captureSql(db, () => ticketsByIds(ctx, []))
    assert.deepStrictEqual(emptyRun.result, [])
    assert.equal(emptyRun.queries.length, 0)

    // 2. getPlanDetail tasks match per-ticket ticket() byte-for-byte
    const detail = getPlanDetail(ctx, planId)
    assert.ok(detail)
    assert.equal(detail.tasks.length, planTicketIds.length)
    const expectedTasks = planTicketIds.map((id) => ticket(ctx, id)!)
    assert.deepStrictEqual(detail.tasks, expectedTasks)

    // 3. Summary fields match listPlans()
    const [listed] = listPlans(ctx)
    assert.ok(listed)
    assert.equal(detail.artifactCount, listed.artifactCount)
    assert.equal(detail.artifactCount, detail.artifacts.length)
    assert.equal(detail.completedTaskCount, listed.completedTaskCount)
    assert.equal(detail.backlogTaskCount, listed.backlogTaskCount)
    assert.equal(detail.needsAttentionCount, listed.needsAttentionCount)
    assert.equal(detail.stepCount, listed.stepCount)
    assert.equal(detail.expandedStepCount, listed.expandedStepCount)
    assert.deepStrictEqual(detail.roles, listed.roles)
  } finally {
    db.close()
  }
})

test('getPlanDetail() executes constant O(1) queries with zero full-table assignment scans across 5, 25, and 50 tickets against 2,000 historical assignments', () => {
  const sizes = [5, 25, 50] as const
  const results: {
    size: number
    queryCount: number
    planArtifactQueries: number
    avgMs: number
  }[] = []

  for (const size of sizes) {
    const { db, planId, planTicketIds, now } = seedBenchmarkDb(size, 2_000)
    try {
      const ctx = { db, now: () => now, projects: [], roles: [] }

      // Capture SQL for getPlanDetail
      const captured = captureSql(db, () => getPlanDetail(ctx, planId))
      assert.ok(captured.result)
      assert.equal(captured.result.tasks.length, size)

      // Zero full-table scans of assignment
      assertNoFullAssignmentScan(db, captured.queries, `getPlanDetail(${size})`)

      // Single-pass plan_artifact query
      const planArtifactQueries = captured.queries.filter((q) =>
        /\bFROM\s+plan_artifact\b/i.test(q.sql),
      ).length
      assert.equal(
        planArtifactQueries,
        1,
        `expected exactly 1 plan_artifact query for size=${size}, got ${planArtifactQueries}`,
      )

      // Single-ticket usage() & usageSummaryByTicket() also avoid full assignment scans
      const singleUsageRun = captureSql(db, () => usage(ctx, planTicketIds[0]))
      assertNoFullAssignmentScan(db, singleUsageRun.queries, `usage(single, ${size})`)
      const singleUsageSumRun = captureSql(db, () => usageSummaryByTicket(ctx, planTicketIds[0]))
      assertNoFullAssignmentScan(
        db,
        singleUsageSumRun.queries,
        `usageSummaryByTicket(single, ${size})`,
      )

      // Warm up & measure average latency over 10 iterations
      getPlanDetail(ctx, planId)
      const iters = 10
      const start = performance.now()
      for (let i = 0; i < iters; i++) {
        getPlanDetail(ctx, planId)
      }
      const avgMs = (performance.now() - start) / iters

      results.push({
        size,
        queryCount: captured.queries.length,
        planArtifactQueries,
        avgMs,
      })
    } finally {
      db.close()
    }
  }

  const [r5, r25, r50] = results
  // Regression guard: fails immediately if getPlanDetail reverts to per-ticket loadTicketView()
  assert.equal(
    r5.queryCount,
    r25.queryCount,
    `query count must remain constant between 5 (${r5.queryCount}) and 25 (${r25.queryCount}) tickets`,
  )
  assert.equal(
    r25.queryCount,
    r50.queryCount,
    `query count must remain constant between 25 (${r25.queryCount}) and 50 (${r50.queryCount}) tickets`,
  )
  assert.ok(
    r50.queryCount <= 45,
    `expected bounded constant queries (<= 45) vs 2,279 baseline, got ${r50.queryCount}`,
  )
  assert.ok(
    r50.avgMs < 50,
    `expected sharp latency reduction (< 50 ms) vs 211.5 ms baseline at 50 tickets, got ${r50.avgMs.toFixed(2)} ms`,
  )
})

test('POST /api/v1/plans/message and POST /api/v1/instruct authorize via getPlanOwner without calling getPlan, executing 2 SQLite queries', async () => {
  const { db, planId } = seedBenchmarkDb(25, 2_000)
  try {
    let getPlanCalls = 0
    let getPlanOwnerCalls = 0
    let sendCalls = 0

    const ownerLookup = (planRef: number | string) => {
      getPlanOwnerCalls++
      if (typeof planRef === 'number' && Number.isInteger(planRef) && planRef > 0) {
        return getPlanOwner(db, planRef) ?? null
      }
      const trimmed = String(planRef ?? '').trim()
      if (/^\d+$/.test(trimmed)) {
        const direct = getPlanOwner(db, Number(trimmed))
        if (direct) return direct
      }
      const resolved = resolvePlanId(db, planRef)
      return resolved ? (getPlanOwner(db, resolved) ?? null) : null
    }

    const deps = {
      hasPlanSessions: true,
      getPlan: () => {
        getPlanCalls++
        throw new Error('getPlan must not be called for plan chat authorization')
      },
      getPlanOwner: ownerLookup,
      sendPlanMessage: (ref: number | string) => {
        sendCalls++
        return {
          ok: true as const,
          planId: typeof ref === 'number' ? ref : planId,
          sessionId: `plan_sess_${planId}`,
          messageId: 1,
        }
      },
    } as unknown as ClientApiDeps

    const initiatorUser: User = { login: 'alice', admin: false }
    const otherUser: User = { login: 'bob', admin: false }
    const adminUser: User = { login: 'root', admin: true }

    // 1. plans/message: 404 for missing plan
    const msg404 = await planRoutes['plans/message'].run(deps, initiatorUser, {
      planId: 999_999,
      text: 'hi',
    })
    assert.deepEqual(msg404, { status: 404, error: 'no such plan 999999' })

    // 2. plans/message: 403 for non-initiator non-admin
    const msg403 = await planRoutes['plans/message'].run(deps, otherUser, {
      planId,
      text: 'hi',
    })
    assert.deepEqual(msg403, {
      status: 403,
      error: 'only the plan initiator or an admin can message this plan',
    })

    // 3. plans/message: 200 for initiator & admin
    const msgOk = await planRoutes['plans/message'].run(deps, initiatorUser, {
      planId,
      text: 'hi',
    })
    assert.equal((msgOk as { ok: boolean }).ok, true)
    const msgAdmin = await planRoutes['plans/message'].run(deps, adminUser, {
      planId,
      text: 'hi',
    })
    assert.equal((msgAdmin as { ok: boolean }).ok, true)

    // 4. instruct (to: plan:<id>): 404, 403, 200
    const inst404 = await conversationRoutes.instruct.run(deps, initiatorUser, {
      to: 'plan:999999',
      text: 'hi',
    })
    assert.deepEqual(inst404, { status: 404, error: 'no such plan 999999' })

    const inst403 = await conversationRoutes.instruct.run(deps, otherUser, {
      to: `plan:${planId}`,
      text: 'hi',
    })
    assert.deepEqual(inst403, {
      status: 403,
      error: 'only the plan initiator or an admin can message this plan',
    })

    const instOk = await conversationRoutes.instruct.run(deps, initiatorUser, {
      to: `plan:${planId}`,
      text: 'hi',
    })
    assert.equal((instOk as { ok: boolean }).ok, true)

    assert.equal(getPlanCalls, 0, 'getPlan must never be invoked by plans/message or instruct')
    assert.equal(getPlanOwnerCalls, 7)
    assert.equal(sendCalls, 3)

    // 5. Verify SQLite query count (2 queries) and sub-1ms runtime for numeric planId owner lookup
    const ownerCaptured = captureSql(db, () => ownerLookup(planId))
    assert.deepEqual(ownerCaptured.result, { id: planId, initiator: 'alice' })
    assert.equal(
      ownerCaptured.queries.length,
      2,
      `expected 2 SQLite queries for numeric planId getPlanOwner, got ${ownerCaptured.queries.length}`,
    )

    const iters = 50
    const t0 = performance.now()
    for (let i = 0; i < iters; i++) ownerLookup(planId)
    const avgOwnerMs = (performance.now() - t0) / iters
    assert.ok(avgOwnerMs < 1, `expected getPlanOwner < 1 ms, got ${avgOwnerMs.toFixed(4)} ms`)
  } finally {
    db.close()
  }
})

function seedCompletedPlanDb(
  stepCount: number,
  opts?: {
    status?: number
    persistSummary?: boolean
    adhocCount?: number
  },
): {
  db: Db
  planId: number
  now: number
  stepTicketIds: string[]
  lastStepTicketId: string
  adhocTicketIds: string[]
} {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const status = opts?.status ?? PLAN_STATUS_CODE.completed
  const persistSummary = opts?.persistSummary ?? true
  const adhocCount = opts?.adhocCount ?? 3

  db.exec('BEGIN')

  const planId = Number(
    db
      .prepare(
        `INSERT INTO plan (
           slug, title, summary, body_markdown, status, project_id, project_name,
           author_role, orchestrator_role, initiator, version, sync_to_project_file,
           completion_summary, completed_at, created_at, updated_at
         ) VALUES (?, ?, ?, ?, ?, NULL, NULL, 'architect', 'architect', 'alice', 1, 0, ?, ?, ?, ?)`,
      )
      .run(
        `completed-plan-${stepCount}`,
        `Completed Plan (${stepCount} steps)`,
        'Completed plan summary',
        '# Plan Body\nExecution details.',
        status,
        persistSummary ? '# 结项总结 · Completed Plan\nPersisted summary text.' : null,
        persistSummary ? now : null,
        100_000,
        now,
      ).lastInsertRowid,
  )

  const insertStep = db.prepare(
    'INSERT INTO plan_step (plan_id, step_key, sort_order, title, description, role, ticket_id) VALUES (?, ?, ?, ?, ?, ?, ?)',
  )
  const insertDep = db.prepare(
    'INSERT INTO plan_step_dep (step_id, depends_on_step_id) VALUES (?, ?)',
  )
  const insertTicket = db.prepare(
    `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, plan_step_id, created_at)
     VALUES (?, ?, ?, ?, '[]', ?, NULL, ?, ?, ?, ?)`,
  )
  const insertAssign = db.prepare(
    `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, created_at)
     VALUES (?, ?, 'ended', 'work', 'do work', '[]', ?, 1, 1, ?)`,
  )
  const insertReport = db.prepare(
    'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
  )

  const stepIds: number[] = []
  const stepTicketIds: string[] = []
  for (let i = 0; i < stepCount; i++) {
    const tid = `CS-${stepCount}-${String(i + 1).padStart(3, '0')}`
    stepTicketIds.push(tid)
    const stepId = Number(
      insertStep.run(
        planId,
        `s${i + 1}`,
        i,
        `Step ${i + 1}`,
        `Description for step ${i + 1}`,
        i % 2 === 0 ? 'coder' : 'reviewer',
        tid,
      ).lastInsertRowid,
    )
    stepIds.push(stepId)
    if (i > 0) {
      if (i === stepCount - 1) {
        // Last step depends on up to 6 prior steps (mixing deliverable & report-only steps).
        for (let d = Math.max(0, i - 6); d < i; d++) {
          insertDep.run(stepId, stepIds[d])
        }
      } else {
        insertDep.run(stepId, stepIds[i - 1])
      }
    }
    insertTicket.run(
      tid,
      `step-${i + 1}`,
      JSON.stringify({ triggerId: `tr-${tid}` }),
      JSON.stringify({ source: 'cli', thread: `cli:${tid}` }),
      JSON.stringify({ reason: 'done' }),
      JSON.stringify({
        capability: 'default',
        dataClass: 'internal',
        initiator: 'alice',
        source: 'cli',
        role: i % 2 === 0 ? 'coder' : 'reviewer',
        planId,
        planStepId: stepId,
      }),
      planId,
      stepId,
      110_000 + i * 10,
    )
    const aid = `A-${tid}`
    insertAssign.run(aid, tid, `sess-${tid}`, 120_000 + i * 10)
    // Earlier non-progress report + latest non-progress report + trailing progress report
    insertReport.run(
      tid,
      aid,
      'ready',
      JSON.stringify({ summary: `Stale summary ${i + 1}` }),
      124_000 + i * 10,
      'role',
    )
    insertReport.run(
      tid,
      aid,
      'ready',
      JSON.stringify({
        summary: `Completed step ${i + 1}`,
        ...(i % 2 === 0
          ? {
              deliverable: {
                kind: 'report',
                title: `Deliverable ${i + 1}`,
                body: `Body for step ${i + 1}`,
                links: [`https://example.com/step/${i + 1}`],
              },
            }
          : {}),
      }),
      125_000 + i * 10,
      'role',
    )
    insertReport.run(
      tid,
      aid,
      'progress',
      JSON.stringify({ summary: `Trailing progress ${i + 1}` }),
      126_000 + i * 10,
      'role',
    )
  }

  const adhocTicketIds: string[] = []
  for (let j = 0; j < adhocCount; j++) {
    const tid = `ADHOC-${stepCount}-${j + 1}`
    adhocTicketIds.push(tid)
    insertTicket.run(
      tid,
      `adhoc-${j + 1}`,
      JSON.stringify({ triggerId: `tr-${tid}` }),
      JSON.stringify({ source: 'cli', thread: `cli:${tid}` }),
      JSON.stringify({ reason: 'done' }),
      JSON.stringify({
        capability: 'default',
        dataClass: 'internal',
        initiator: 'alice',
        source: 'cli',
        role: 'coder',
        planId,
      }),
      planId,
      null,
      150_000 + j * 10,
    )
    setState(db, `ticket_title:${tid}`, `Adhoc Rework ${j + 1}`)
    const aid = `A-${tid}`
    insertAssign.run(aid, tid, `sess-${tid}`, 151_000 + j * 10)
    insertReport.run(
      tid,
      aid,
      'ready',
      JSON.stringify({ summary: `Finished adhoc rework ${j + 1}` }),
      152_000 + j * 10,
      'role',
    )
  }

  db.exec('COMMIT')
  return {
    db,
    planId,
    now,
    stepTicketIds,
    lastStepTicketId: stepTicketIds[stepTicketIds.length - 1],
    adhocTicketIds,
  }
}

test('listLatestNonProgressReportsForTickets() skips progress reports and handles empty input in 0 queries', () => {
  const { db, stepTicketIds } = seedCompletedPlanDb(5)
  try {
    const empty = captureSql(db, () => listLatestNonProgressReportsForTickets(db, []))
    assert.equal(empty.result.size, 0)
    assert.equal(empty.queries.length, 0)

    const batched = captureSql(db, () => listLatestNonProgressReportsForTickets(db, stepTicketIds))
    assert.equal(batched.queries.length, 1)
    assert.equal(batched.result.size, 5)
    for (let i = 0; i < stepTicketIds.length; i++) {
      const rep = batched.result.get(stepTicketIds[i])
      assert.ok(rep)
      assert.equal(rep.status, 'ready')
      assert.match(rep.data, new RegExp(`Completed step ${i + 1}`))
    }
  } finally {
    db.close()
  }
})

function isLatestNonProgressReportQuery(sql: string): boolean {
  return (
    /\bFROM\s+report\b[\s\S]*\bORDER BY id DESC LIMIT 1\b/i.test(sql) ||
    /\bMAX\(id\)\s+AS\s+max_id\b[\s\S]*\bFROM\s+report\b[\s\S]*status\s*!=\s*'progress'/i.test(sql)
  )
}

test('getPlanDetail() on completed plans executes constant queries across 10, 50, and 100 steps with zero summary report queries and no duplicate scans', () => {
  const sizes = [10, 50, 100] as const
  const persistedCounts: number[] = []
  const legacyCounts: number[] = []

  for (const size of sizes) {
    // 1. Persisted completion_summary path
    const seeded = seedCompletedPlanDb(size, { persistSummary: true })
    try {
      const ctx = { db: seeded.db, now: () => seeded.now, projects: [], roles: [] }
      const captured = captureSql(seeded.db, () => getPlanDetail(ctx, seeded.planId))
      assert.ok(captured.result)
      assert.equal(
        captured.result.completionSummary,
        '# 结项总结 · Completed Plan\nPersisted summary text.',
      )
      assert.equal(captured.result.completedAt, seeded.now)
      assert.equal(captured.result.durationMs, seeded.now - 110_000)

      // Zero completion-summary latest-report queries (single or grouped)
      const latestReportQueries = captured.queries.filter((q) =>
        isLatestNonProgressReportQuery(q.sql),
      )
      assert.equal(
        latestReportQueries.length,
        0,
        `expected 0 latest-report queries when completion_summary is persisted (size=${size}), got ${latestReportQueries.length}`,
      )

      // No duplicate plan_step, plan_step_dep, or plan-scoped ticket scans
      const planStepScans = captured.queries.filter((q) =>
        /\bFROM\s+plan_step\b/i.test(q.sql),
      ).length
      const planStepDepScans = captured.queries.filter((q) =>
        /\bFROM\s+plan_step_dep\b/i.test(q.sql),
      ).length
      const planTicketScans = captured.queries.filter((q) =>
        /\bFROM\s+ticket\b[\s\S]*\bplan_id\s*=/i.test(q.sql),
      ).length
      assert.equal(planStepScans, 1, `expected 1 plan_step scan (size=${size})`)
      assert.equal(planStepDepScans, 1, `expected 1 plan_step_dep scan (size=${size})`)
      assert.equal(planTicketScans, 1, `expected 1 plan-scoped ticket scan (size=${size})`)

      persistedCounts.push(captured.queries.length)
    } finally {
      seeded.db.close()
    }

    // 2. Legacy on-demand summary synthesis path (completion_summary IS NULL)
    const legacy = seedCompletedPlanDb(size, { persistSummary: false })
    try {
      const ctx = { db: legacy.db, now: () => legacy.now, projects: [], roles: [] }
      const captured = captureSql(legacy.db, () => getPlanDetail(ctx, legacy.planId))
      assert.ok(captured.result)
      assert.match(captured.result.completionSummary ?? '', /结项总结 · Completed Plan/)
      assert.match(captured.result.completionSummary ?? '', /Adhoc Rework 1/)

      const latestReportQueries = captured.queries.filter((q) =>
        isLatestNonProgressReportQuery(q.sql),
      )
      assert.equal(
        latestReportQueries.length,
        1,
        `expected 1 batched report query for legacy summary synthesis (size=${size}), got ${latestReportQueries.length}`,
      )

      const planStepScans = captured.queries.filter((q) =>
        /\bFROM\s+plan_step\b/i.test(q.sql),
      ).length
      const planStepDepScans = captured.queries.filter((q) =>
        /\bFROM\s+plan_step_dep\b/i.test(q.sql),
      ).length
      const planTicketScans = captured.queries.filter((q) =>
        /\bFROM\s+ticket\b[\s\S]*\bplan_id\s*=/i.test(q.sql),
      ).length
      assert.equal(planStepScans, 1, `expected 1 plan_step scan on legacy path (size=${size})`)
      assert.equal(
        planStepDepScans,
        1,
        `expected 1 plan_step_dep scan on legacy path (size=${size})`,
      )
      assert.equal(
        planTicketScans,
        1,
        `expected 1 plan-scoped ticket scan on legacy path (size=${size})`,
      )

      legacyCounts.push(captured.queries.length)
    } finally {
      legacy.db.close()
    }
  }

  assert.equal(persistedCounts[0], persistedCounts[1])
  assert.equal(persistedCounts[1], persistedCounts[2])
  assert.equal(legacyCounts[0], legacyCounts[1])
  assert.equal(legacyCounts[1], legacyCounts[2])
})

test('planContextItemsForTicket() executes constant queries across 10, 50, and 100 steps for both step tickets and rework tickets', () => {
  const sizes = [10, 50, 100] as const
  const stepCounts: number[] = []
  const reworkCounts: number[] = []

  for (const size of sizes) {
    const seeded = seedCompletedPlanDb(size, { persistSummary: true })
    try {
      const ctx = { db: seeded.db, now: () => seeded.now }

      // Step ticket with 6 prerequisites (3 with deliverables, 3 report-only fallbacks)
      const stepCap = captureSql(seeded.db, () =>
        planContextItemsForTicket(ctx, seeded.lastStepTicketId),
      )
      assert.equal(stepCap.result.length, 1)
      assert.match(stepCap.result[0].text, /Completed Prerequisite Deliverables/)
      assert.match(stepCap.result[0].text, new RegExp(`Deliverable ${size - 1}`))
      assert.match(stepCap.result[0].text, new RegExp(`Completed step ${size - 2}`))

      const stepLatestReportQueries = stepCap.queries.filter((q) =>
        isLatestNonProgressReportQuery(q.sql),
      )
      assert.ok(
        stepLatestReportQueries.length <= 1,
        `expected at most 1 batched report query for prerequisite fallbacks (size=${size}), got ${stepLatestReportQueries.length}`,
      )
      stepCounts.push(stepCap.queries.length)

      // Ad-hoc rework ticket referencing all N completed steps
      const reworkCap = captureSql(seeded.db, () =>
        planContextItemsForTicket(ctx, seeded.adhocTicketIds[0]),
      )
      assert.equal(reworkCap.result.length, 1)
      assert.match(reworkCap.result[0].text, /Completed Steps & Previous Execution Results/)
      assert.match(reworkCap.result[0].text, /s1 \(Step 1, phase=ended\): Completed step 1/)
      assert.match(
        reworkCap.result[0].text,
        new RegExp(`s${size} \\(Step ${size}, phase=ended\\): Completed step ${size}`),
      )

      const reworkLatestReportQueries = reworkCap.queries.filter((q) =>
        isLatestNonProgressReportQuery(q.sql),
      )
      assert.equal(
        reworkLatestReportQueries.length,
        1,
        `expected 1 batched report query for rework ticket (size=${size}), got ${reworkLatestReportQueries.length}`,
      )
      reworkCounts.push(reworkCap.queries.length)
    } finally {
      seeded.db.close()
    }
  }

  assert.equal(stepCounts[0], stepCounts[1])
  assert.equal(stepCounts[1], stepCounts[2])
  assert.equal(reworkCounts[0], reworkCounts[1])
  assert.equal(reworkCounts[1], reworkCounts[2])
})

test('notePlanStatus() and acceptPlan() execute constant report and hub_state queries across 10, 50, and 100 steps', () => {
  const sizes = [10, 50, 100] as const
  const noteReportCounts: number[] = []
  const noteStateCounts: number[] = []
  const acceptReportCounts: number[] = []
  const acceptStateCounts: number[] = []

  for (const size of sizes) {
    const seeded = seedCompletedPlanDb(size, {
      status: PLAN_STATUS_CODE.executing,
      persistSummary: false,
      adhocCount: 5,
    })
    try {
      const ctx = {
        db: seeded.db,
        now: () => seeded.now,
        projects: [],
        roles: [],
        lifecycleHooks: [],
      } as unknown as Parameters<typeof notePlanStatus>[0]

      const noteCap = captureSql(seeded.db, () => notePlanStatus(ctx, seeded.planId))
      assert.equal(noteCap.result, 'pending_acceptance')
      const afterNote = getPlanById(seeded.db, seeded.planId)
      assert.ok(afterNote?.completionSummary)
      assert.match(afterNote.completionSummary, /Adhoc Rework 1/)
      assert.match(afterNote.completionSummary, new RegExp(`Completed step ${size}`))

      noteReportCounts.push(
        noteCap.queries.filter((q) => isLatestNonProgressReportQuery(q.sql)).length,
      )
      noteStateCounts.push(
        noteCap.queries.filter((q) => /\bFROM\s+hub_state\b/i.test(q.sql)).length,
      )

      const acceptCap = captureSql(seeded.db, () =>
        acceptPlan(ctx, seeded.planId, { by: { login: 'alice', admin: true } }),
      )
      assert.equal(acceptCap.result.ok, true)
      const afterAccept = getPlanById(seeded.db, seeded.planId)
      assert.ok(afterAccept?.completionSummary)
      assert.match(afterAccept.completionSummary, /Adhoc Rework 5/)

      acceptReportCounts.push(
        acceptCap.queries.filter((q) => isLatestNonProgressReportQuery(q.sql)).length,
      )
      acceptStateCounts.push(
        acceptCap.queries.filter((q) => /\bFROM\s+hub_state\b/i.test(q.sql)).length,
      )
    } finally {
      seeded.db.close()
    }
  }

  assert.equal(noteReportCounts[0], 1)
  assert.equal(noteReportCounts[0], noteReportCounts[1])
  assert.equal(noteReportCounts[1], noteReportCounts[2])
  assert.equal(noteStateCounts[0], noteStateCounts[1])
  assert.equal(noteStateCounts[1], noteStateCounts[2])

  assert.equal(acceptReportCounts[0], 1)
  assert.equal(acceptReportCounts[0], acceptReportCounts[1])
  assert.equal(acceptReportCounts[1], acceptReportCounts[2])
  assert.equal(acceptStateCounts[0], acceptStateCounts[1])
  assert.equal(acceptStateCounts[1], acceptStateCounts[2])
})

test('getPlanDetail() summary mode (includeArtifactBodies: false) omits artifact/stepReport bodies, avoids duplicating pinned markdown, and cuts payload size >70%', async () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const bodyMarkdown = `# Plan Design\nPLAN_DOC_UNIQUE_MARKER\n${'P'.repeat(20 * 1024)}`
  const completionSummary = `# Completion Summary\nCOMPLETION_SUMMARY_UNIQUE_MARKER\n${'S'.repeat(4 * 1024)}`
  const execArtifactBody = `# Execution Artifact\n\n${'A'.repeat(10 * 1024)}`
  const stepReportBody = `# Step Process Report\n\n${'R'.repeat(10 * 1024)}`

  try {
    db.exec('BEGIN')
    const planId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, completion_summary, status, version, initiator, created_at, updated_at, completed_at)
           VALUES ('summary-bench-plan', 'Summary Bench Plan', 'Short summary', ?, ?, ?, 1, 'alice', ?, ?, ?)`,
        )
        .run(
          bodyMarkdown,
          completionSummary,
          PLAN_STATUS_CODE.completed,
          now - 10_000,
          now - 1_000,
          now - 500,
        ).lastInsertRowid,
    )

    const insertStep = db.prepare(
      `INSERT INTO plan_step (plan_id, step_key, sort_order, title, description, role, ticket_id)
       VALUES (?, ?, ?, ?, ?, 'coder', ?)`,
    )
    const insertTicket = db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, plan_step_id, created_at)
       VALUES (?, ?, '{}', '{}', '[]', '{"at":1700000000000,"reason":"done"}', NULL, ?, ?, ?, ?)`,
    )
    const insertAssign = db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, accepted, attempt, created_at)
       VALUES (?, ?, 'done', 'work', 'run', '[]', 1, 1, ?)`,
    )
    const insertReport = db.prepare(
      `INSERT INTO report (ticket_id, assignment_id, status, data, at, origin)
       VALUES (?, ?, ?, ?, ?, 'role')`,
    )

    // 20 execution artifacts (10 KiB each) + 20 step process reports (10 KiB each) across 20 steps
    const statuses = ['waiting', 'blocked', 'failed', 'dropped'] as const
    for (let i = 1; i <= 20; i++) {
      const tid = `BENCH-T-${i}`
      const stepId = Number(
        insertStep.run(planId, `S${i}`, i, `Step ${i}`, `Desc ${i}`, tid).lastInsertRowid,
      )
      insertTicket.run(
        tid,
        `step-${i}`,
        JSON.stringify({ role: 'coder', initiator: 'alice' }),
        planId,
        stepId,
        now - 9_000 + i * 10,
      )
      const aStep = `A-bench-step-${i}`
      const aFinal = `A-bench-final-${i}`
      insertAssign.run(aStep, tid, now - 8_000 + i * 10)
      insertAssign.run(aFinal, tid, now - 7_000 + i * 10)

      // Non-ready step process report (10 KiB)
      insertReport.run(
        tid,
        aStep,
        statuses[(i - 1) % statuses.length],
        JSON.stringify({
          status: statuses[(i - 1) % statuses.length],
          summary: `Step ${i} intermediate report`,
          deliverable: {
            kind: 'handoff',
            title: `Step ${i} Process Report`,
            body: `${stepReportBody} #${i}`,
          },
        }),
        now - 8_000 + i * 10 + 1,
      )

      // Ready execution artifact (10 KiB)
      insertReport.run(
        tid,
        aFinal,
        'ready',
        JSON.stringify({
          status: 'ready',
          summary: `Step ${i} ready`,
          deliverable: {
            kind: 'report',
            title: `Step ${i} Deliverable`,
            body: `${execArtifactBody} #${i}`,
          },
        }),
        now - 7_000 + i * 10 + 1,
      )
    }

    // Also add 1 body-less PR deliverable to verify hasBody: false accuracy
    const prTid = 'BENCH-PR-ONLY'
    const prStepId = Number(
      insertStep.run(planId, 'S21', 21, 'PR Only Step', 'PR only', prTid).lastInsertRowid,
    )
    insertTicket.run(
      prTid,
      'pr-only',
      JSON.stringify({ role: 'coder', initiator: 'alice' }),
      planId,
      prStepId,
      now - 6_000,
    )
    insertAssign.run('A-bench-pr', prTid, now - 6_000)
    insertReport.run(
      prTid,
      'A-bench-pr',
      'ready',
      JSON.stringify({
        status: 'ready',
        summary: 'PR opened',
        pr: 'https://github.com/acme/repo/pull/999',
      }),
      now - 5_999,
    )

    // Add a curated plan_artifact to verify summary omission (hasBody: true, body omitted)
    const curatedArt = upsertPlanArtifact(db, {
      planId,
      key: 'curated-spec',
      kind: 'document',
      title: 'Curated Plan Spec',
      body: 'CURATED_PLAN_ARTIFACT_BODY_MARKER ' + 'C'.repeat(4 * 1024),
      role: 'architect',
      at: now - 1_000,
    })
    const curatedReportId = -(1_000_000 + curatedArt.id)

    // Add a journal entry with planId so EXPLAIN QUERY PLAN runs on a populated journal table
    db.prepare(`INSERT INTO journal (at, kind, data) VALUES (?, 'plan.status_changed', ?)`).run(
      now - 500,
      JSON.stringify({ planId, to: 'completed' }),
    )
    db.exec('COMMIT')

    const ctx = { db, now: () => now, projects: [], lifecycleHooks: [] }

    // 1. Default (omitted) and explicit includeArtifactBodies: true must be byte-for-byte equivalent,
    //    and EXPLAIN QUERY PLAN on the actual captured journal SQL must use journal_plan index.
    const tFull0 = performance.now()
    const { result: fullDefaultResult, queries: detailQueries } = captureSql(db, () =>
      getPlanDetail(ctx, planId),
    )
    const fullDefault = fullDefaultResult!
    const fullDefaultJson = JSON.stringify(fullDefault)
    const fullMs = performance.now() - tFull0

    const journalQueries = detailQueries.filter(
      (q) =>
        /\bFROM\s+journal\b/i.test(q.sql) && /json_extract\(data,\s*'\$\.planId'\)/i.test(q.sql),
    )
    assert.ok(
      journalQueries.length > 0,
      'expected getPlanDetail to execute listPlanTimelineJournal query against journal table',
    )
    for (const q of journalQueries) {
      const journalPlan = explainQueryPlan(db, q.sql, q.params)
      assert.ok(
        journalPlan.some((line) => /\bUSING\s+INDEX\s+journal_plan\b/i.test(line)),
        `expected captured listPlanTimelineJournal SQL to use journal_plan index, got: ${journalPlan.join(' | ')}\nSQL: ${q.sql}`,
      )
    }

    const fullExplicit = getPlanDetail(ctx, planId, { includeArtifactBodies: true })!
    assert.equal(JSON.stringify(fullExplicit), fullDefaultJson)

    // 3. Summary mode (includeArtifactBodies: false)
    const tSummary0 = performance.now()
    const summaryDetail = getPlanDetail(ctx, planId, { includeArtifactBodies: false })!
    const summaryJson = JSON.stringify(summaryDetail)
    const summaryMs = performance.now() - tSummary0

    assert.equal(summaryDetail.bodyMarkdown, bodyMarkdown)
    assert.equal(summaryDetail.completionSummary, completionSummary)
    assert.equal(summaryDetail.artifacts.length, fullDefault.artifacts.length)
    assert.equal(summaryDetail.stepReports.length, fullDefault.stepReports.length)
    assert.equal(summaryDetail.stepReports.length, 20)

    // Every artifact and stepReport in summary mode must omit body and set hasBody accurately
    for (const art of [...summaryDetail.artifacts, ...summaryDetail.stepReports]) {
      assert.equal('body' in art, false, `expected body omitted for reportId=${art.reportId}`)
      assert.equal(typeof art.hasBody, 'boolean')
    }
    const pinnedSummary = summaryDetail.artifacts.find((a) => a.kind === 'summary')!
    const pinnedPlanDoc = summaryDetail.artifacts.find((a) => a.kind === 'plan_doc')!
    const curatedSummaryArt = summaryDetail.artifacts.find((a) => a.reportId === curatedReportId)!
    const curatedFullArt = fullDefault.artifacts.find((a) => a.reportId === curatedReportId)!
    const prOnlyArtifact = summaryDetail.artifacts.find(
      (a) => a.pr === 'https://github.com/acme/repo/pull/999',
    )!
    assert.equal(pinnedSummary.reportId, -(planId * 1000 + 1))
    assert.equal(pinnedSummary.hasBody, true)
    assert.equal(pinnedPlanDoc.reportId, -planId)
    assert.equal(pinnedPlanDoc.hasBody, true)
    assert.ok(curatedSummaryArt, 'expected curated plan_artifact in summary mode')
    assert.equal('body' in curatedSummaryArt, false)
    assert.equal(curatedSummaryArt.hasBody, true)
    assert.ok(curatedFullArt.body?.includes('CURATED_PLAN_ARTIFACT_BODY_MARKER'))
    assert.equal(prOnlyArtifact.hasBody, false)

    // Top-level bodyMarkdown and completionSummary must appear twice in full mode (top-level + pinned)
    // and only once in summary mode (top-level only)
    assert.equal(fullDefaultJson.split('PLAN_DOC_UNIQUE_MARKER').length - 1, 2)
    assert.equal(fullDefaultJson.split('COMPLETION_SUMMARY_UNIQUE_MARKER').length - 1, 2)
    assert.equal(summaryJson.split('PLAN_DOC_UNIQUE_MARKER').length - 1, 1)
    assert.equal(summaryJson.split('COMPLETION_SUMMARY_UNIQUE_MARKER').length - 1, 1)

    // Payload benchmark assertion (>70% reduction)
    const fullBytes = Buffer.byteLength(fullDefaultJson)
    const summaryBytes = Buffer.byteLength(summaryJson)
    const reductionPct = ((fullBytes - summaryBytes) / fullBytes) * 100
    assert.ok(
      reductionPct > 70,
      `expected >70% payload reduction, got ${reductionPct.toFixed(1)}% (full=${fullBytes}B in ${fullMs.toFixed(2)}ms, summary=${summaryBytes}B in ${summaryMs.toFixed(2)}ms)`,
    )

    // 4. Route validation & forwarding on plans/detail
    const calls: Array<{ planRef: number | string; opts?: { includeArtifactBodies?: boolean } }> =
      []
    const deps = {
      getPlan: (planRef: number | string, opts?: { includeArtifactBodies?: boolean }) => {
        calls.push({ planRef, opts })
        return getPlanDetail(ctx, planRef, opts)
      },
      planInitiator: (planRef: number | string) => {
        const id = resolvePlanId(db, planRef)
        return id ? getPlanOwner(db, id)?.initiator : undefined
      },
    } as unknown as ClientApiDeps
    const alice: User = { login: 'alice', admin: false }

    const defaultRes = (await planRoutes['plans/detail'].run(deps, alice, { planId })) as {
      plan: { artifacts: { body?: string }[] }
    }
    assert.equal(calls.at(-1)?.opts, undefined)
    assert.ok(defaultRes.plan.artifacts.some((a) => typeof a.body === 'string'))

    const summaryRes = (await planRoutes['plans/detail'].run(deps, alice, {
      planId,
      includeArtifactBodies: false,
    })) as { plan: { artifacts: { body?: string; hasBody?: boolean }[] } }
    assert.deepEqual(calls.at(-1)?.opts, { includeArtifactBodies: false })
    assert.ok(summaryRes.plan.artifacts.every((a) => !('body' in a)))

    const stringFalseRes = (await planRoutes['plans/detail'].run(deps, alice, {
      planId,
      includeArtifactBodies: 'false',
    })) as { plan: { artifacts: { body?: string }[] } }
    assert.deepEqual(calls.at(-1)?.opts, { includeArtifactBodies: false })
    assert.ok(stringFalseRes.plan.artifacts.every((a) => !('body' in a)))

    const invalidRes = (await planRoutes['plans/detail'].run(deps, alice, {
      planId,
      includeArtifactBodies: 'invalid',
    })) as { status?: number; error?: string }
    assert.equal(invalidRes.status, 400)

    // Non-owner must receive 403 even with includeArtifactBodies: false, while readonly_debug gets 200.
    const bob: User = { login: 'bob', admin: false }
    const callsBeforeBob = calls.length
    const forbiddenRes = (await planRoutes['plans/detail'].run(deps, bob, {
      planId,
      includeArtifactBodies: false,
    })) as { status?: number; error?: string }
    assert.equal(forbiddenRes.status, 403)
    assert.equal(calls.length, callsBeforeBob, 'getPlan must not be invoked for unauthorized user')

    const debugUser: User = { login: 'inspector', admin: false, scope: 'readonly_debug' }
    const debugRes = (await planRoutes['plans/detail'].run(deps, debugUser, {
      planId,
      includeArtifactBodies: false,
    })) as { status?: number; plan?: { artifacts: { body?: string; hasBody?: boolean }[] } }
    assert.equal(debugRes.status, undefined)
    assert.ok(debugRes.plan)
    assert.ok(debugRes.plan.artifacts.every((a) => !('body' in a)))
  } finally {
    db.close()
  }
})
