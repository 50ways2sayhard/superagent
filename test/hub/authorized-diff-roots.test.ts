// Regression tests for slim batched queries in listAuthorizedDiffRoots:
// - Exact authorization semantics across planId, ticketId, workspace targets, artifact diffTargets,
//   report diffTargets, malformed JSON, and legacy DBs without plan_artifact
// - Constant O(1) SQL statement count independent of ticket count (no N+1 per-ticket loop)
// - Index usage verification via EXPLAIN QUERY PLAN and absence of SELECT * / body_markdown reads
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import { createClientApiQueries } from '../../src/hub/store/client-queries.ts'
import { insertPlan, upsertPlanArtifact } from '../../src/hub/repos/plans.ts'
import { upsertPlanTarget } from '../../src/hub/repos/hooks.ts'
import {
  listNonProgressReportDiffTargetsForPlan,
  listNonProgressReportDiffTargetsForTicket,
} from '../../src/hub/repos/assignments.ts'

interface CapturedSql {
  sql: string
  params: unknown[]
}

function captureSql<T>(db: Db, fn: () => T): { result: T; queries: CapturedSql[] } {
  const queries: CapturedSql[] = []
  const origPrepare = db.prepare.bind(db)
  db.prepare = ((sql: string) => {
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
  try {
    return { result: fn(), queries }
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

function seedPlan(
  db: Db,
  opts: {
    slug: string
    initiator: string
    ticketCount: number
    reportsPerTicket?: number
    now?: number
  },
): { planId: number; ticketIds: string[] } {
  const now = opts.now ?? 1_700_000_000_000
  const planId = insertPlan(db, {
    sessionId: `sess-${opts.slug}`,
    slug: opts.slug,
    title: `Plan ${opts.slug}`,
    summary: 'Test plan',
    bodyMarkdown: 'm'.repeat(16_000),
    status: 1,
    projectId: null,
    projectName: null,
    authorRole: null,
    orchestratorRoleId: null,
    orchestratorRole: null,
    planningTicketId: null,
    initiator: opts.initiator,
    syncToProjectFile: false,
    createdAt: now,
    updatedAt: now,
  })

  upsertPlanArtifact(db, {
    planId,
    key: 'art-with-diff',
    kind: 'diff',
    title: 'Artifact with diffTargets',
    body: 'b'.repeat(4_000),
    links: ['https://example.com/pr/1'],
    diffTargets: [{ repoPath: `/tmp/${opts.slug}/art-repo`, scope: 'working' }],
    at: now,
  })
  upsertPlanArtifact(db, {
    planId,
    key: 'art-no-diff',
    kind: 'document',
    title: 'Artifact without diffTargets',
    body: 'b'.repeat(4_000),
    at: now + 1,
  })

  upsertPlanTarget(db, {
    planId,
    key: 'ws-main',
    path: `  /tmp/${opts.slug}/ws-repo  `,
    kind: 'workspace',
    baseline: { method: 'git', ref: 'a'.repeat(40), capturedAt: now },
    createdBy: opts.initiator,
    now,
  })
  upsertPlanTarget(db, {
    planId,
    key: 'temp-dir',
    path: `/tmp/${opts.slug}/temp-ignored`,
    kind: 'temp',
    createdBy: opts.initiator,
    now: now + 1,
  })

  const insertTicket = db.prepare(
    'INSERT INTO ticket (id, short_name, channel, mandate, placement, plan_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
  )
  const insertReport = db.prepare(
    'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
  )
  const reportsPerTicket = opts.reportsPerTicket ?? 3
  const ticketIds: string[] = []
  for (let i = 0; i < opts.ticketCount; i++) {
    const tid = `${opts.slug}-T-${i + 1}`
    ticketIds.push(tid)
    insertTicket.run(
      tid,
      tid,
      'cli',
      JSON.stringify({ text: 'work' }),
      JSON.stringify({ initiator: opts.initiator }),
      planId,
      now + i,
    )
    for (let r = 0; r < reportsPerTicket; r++) {
      const hasDiff = i % 5 === 0 && r === 0
      insertReport.run(
        tid,
        `${tid}-A-${r}`,
        'ready',
        JSON.stringify({
          status: 'ready',
          summary: 's'.repeat(4_000),
          ...(hasDiff
            ? { diffTargets: [{ repoPath: `/tmp/${opts.slug}/rep-repo-${i}`, scope: 'working' }] }
            : {}),
        }),
        now + i * 10 + r,
      )
    }
    // Progress reports must be ignored
    insertReport.run(
      tid,
      `${tid}-A-prog`,
      'progress',
      JSON.stringify({
        status: 'progress',
        diffTargets: [{ repoPath: `/tmp/${opts.slug}/progress-ignored-${i}`, scope: 'working' }],
      }),
      now + i * 10 + 99,
    )
  }

  return { planId, ticketIds }
}

test('listAuthorizedDiffRoots enforces ownership, cleans targets, deduplicates, and skips malformed JSON', () => {
  const db = openStore(':memory:')
  try {
    const queries = createClientApiQueries(db, () => [])
    const { planId, ticketIds } = seedPlan(db, {
      slug: 'auth-parity',
      initiator: 'alice',
      ticketCount: 2,
      reportsPerTicket: 1,
    })

    // Add a malformed artifact meta_json, a non-array diffTargets artifact, and an empty-array artifact
    db.prepare(
      `INSERT INTO plan_artifact (plan_id, key, kind, title, links_json, meta_json, created_at, updated_at)
       VALUES (?, 'art-malformed', 'note', 'bad', '[]', '{not-valid-json', 1, 1),
              (?, 'art-non-array', 'note', 'non-array', '[]', '{"diffTargets":"oops"}', 2, 2),
              (?, 'art-empty', 'note', 'empty', '[]', '{"diffTargets":[]}', 3, 3),
              (?, 'art-invalid-target', 'note', 'invalid', '[]', '{"diffTargets":[{"repoPath":"/tmp/auth-parity/bad\\npath"},{"repoPath":"/tmp/auth-parity/art-repo","scope":"working"}]}', 4, 4)`,
    ).run(planId, planId, planId, planId)

    // Add a blank workspace target (must be skipped) and an output target (must be skipped)
    upsertPlanTarget(db, {
      planId,
      key: 'ws-blank',
      path: '   ',
      kind: 'workspace',
      createdBy: 'alice',
      now: 10,
    })
    upsertPlanTarget(db, {
      planId,
      key: 'out-dir',
      path: '/tmp/auth-parity/output-ignored',
      kind: 'output',
      createdBy: 'alice',
      now: 11,
    })

    // Add malformed JSON report, non-array diffTargets report, invalid repoPath report, and duplicate repoPath report
    db.prepare(
      `INSERT INTO report (ticket_id, assignment_id, status, data, at)
       VALUES (?, 'bad-1', 'ready', '{malformed-json', 100),
              (?, 'bad-2', 'ready', '{"diffTargets":123}', 101),
              (?, 'bad-3', 'ready', '{"diffTargets":[{"repoPath":"/tmp/auth-parity/bad\\0null"},{"repoPath":"/tmp/auth-parity/rep-repo-0","scope":"working"}]}', 102)`,
    ).run(ticketIds[0], ticketIds[0], ticketIds[0])

    // Add an independent ticket owned by alice and another owned by bob
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, placement, plan_id, created_at)
       VALUES ('T-alice-solo', 'T-alice-solo', 'cli', '{}', '{"initiator":"alice"}', NULL, 200),
              ('T-bob-solo', 'T-bob-solo', 'cli', '{}', '{"initiator":"bob"}', NULL, 201)`,
    ).run()
    db.prepare(
      `INSERT INTO report (ticket_id, assignment_id, status, data, at)
       VALUES ('T-alice-solo', 'A-solo-1', 'ready', '{"diffTargets":[{"repoPath":"/tmp/solo/alice-repo","scope":"working"}]}', 210),
              ('T-alice-solo', 'A-solo-2', 'progress', '{"diffTargets":[{"repoPath":"/tmp/solo/alice-progress","scope":"working"}]}', 211),
              ('T-alice-solo', 'A-solo-3', 'ready', '{broken', 212),
              ('T-bob-solo', 'A-bob-1', 'ready', '{"diffTargets":[{"repoPath":"/tmp/solo/bob-repo","scope":"working"}]}', 220)`,
    ).run()

    // 1. Admin bypass returns [] with 0 SQL queries
    const adminCap = captureSql(db, () =>
      queries.listAuthorizedDiffRoots({ login: 'admin', admin: true }, { planId }),
    )
    assert.deepEqual(adminCap.result, [])
    assert.equal(adminCap.queries.length, 0)

    // 2. Owned plan returns exact deduplicated set
    const alicePlanRoots = queries
      .listAuthorizedDiffRoots({ login: 'alice', admin: false }, { planId })
      .sort()
    assert.deepEqual(alicePlanRoots, [
      '/tmp/auth-parity/art-repo',
      '/tmp/auth-parity/rep-repo-0',
      '/tmp/auth-parity/ws-repo',
    ])

    // 3. Unowned plan returns [] and stops after ownership check
    const bobPlanCap = captureSql(db, () =>
      queries.listAuthorizedDiffRoots({ login: 'bob', admin: false }, { planId }),
    )
    assert.deepEqual(bobPlanCap.result, [])
    const bobDomainQueries = bobPlanCap.queries.filter((q) => !q.sql.includes('sqlite_master'))
    assert.equal(bobDomainQueries.length, 1)

    // 4. Owned ticket returns only non-progress report diffTargets
    const aliceTicketCap = captureSql(db, () =>
      queries.listAuthorizedDiffRoots(
        { login: 'alice', admin: false },
        { ticketId: 'T-alice-solo' },
      ),
    )
    assert.deepEqual(aliceTicketCap.result, ['/tmp/solo/alice-repo'])
    assert.equal(aliceTicketCap.queries.length, 2)
    assert.ok(aliceTicketCap.queries.every((q) => !/SELECT\s+\*/i.test(q.sql)))

    // 5. Unowned ticket returns []
    assert.deepEqual(
      queries.listAuthorizedDiffRoots({ login: 'alice', admin: false }, { ticketId: 'T-bob-solo' }),
      [],
    )

    // 6. Combined planId + ticketId combinations
    assert.deepEqual(
      queries
        .listAuthorizedDiffRoots(
          { login: 'alice', admin: false },
          { planId, ticketId: 'T-alice-solo' },
        )
        .sort(),
      [
        '/tmp/auth-parity/art-repo',
        '/tmp/auth-parity/rep-repo-0',
        '/tmp/auth-parity/ws-repo',
        '/tmp/solo/alice-repo',
      ],
    )
    assert.deepEqual(
      queries
        .listAuthorizedDiffRoots(
          { login: 'alice', admin: false },
          { planId, ticketId: 'T-bob-solo' },
        )
        .sort(),
      ['/tmp/auth-parity/art-repo', '/tmp/auth-parity/rep-repo-0', '/tmp/auth-parity/ws-repo'],
    )
    assert.deepEqual(
      queries.listAuthorizedDiffRoots(
        { login: 'bob', admin: false },
        { planId, ticketId: 'T-bob-solo' },
      ),
      ['/tmp/solo/bob-repo'],
    )
  } finally {
    db.close()
  }
})

test('listAuthorizedDiffRoots executes constant O(1) SQL statements independent of ticket count', () => {
  const db10 = openStore(':memory:')
  const db100 = openStore(':memory:')
  try {
    const plan10 = seedPlan(db10, { slug: 'scale-10', initiator: 'alice', ticketCount: 10 })
    const plan100 = seedPlan(db100, { slug: 'scale-100', initiator: 'alice', ticketCount: 100 })

    const queries10 = createClientApiQueries(db10, () => [])
    const queries100 = createClientApiQueries(db100, () => [])

    const cap10 = captureSql(db10, () =>
      queries10.listAuthorizedDiffRoots(
        { login: 'alice', admin: false },
        { planId: plan10.planId },
      ),
    )
    const cap100 = captureSql(db100, () =>
      queries100.listAuthorizedDiffRoots(
        { login: 'alice', admin: false },
        { planId: plan100.planId },
      ),
    )

    // Exact expected roots: 1 artifact + 1 workspace + ceil(T/5) report roots
    assert.equal(cap10.result.length, 4)
    assert.equal(cap100.result.length, 22)

    // Total SQL statement count must be strictly constant between 10 and 100 tickets
    assert.equal(cap10.queries.length, cap100.queries.length)

    // Domain SQL queries (excluding sqlite_master table-existence checks) must be constant 4:
    // 1. plan owner check, 2. plan_artifact diffTargets, 3. plan_target workspace paths, 4. batched report join
    const domain10 = cap10.queries.filter((q) => !q.sql.includes('sqlite_master'))
    const domain100 = cap100.queries.filter((q) => !q.sql.includes('sqlite_master'))
    assert.equal(domain10.length, 4)
    assert.equal(domain100.length, 4)

    // No SELECT * or body_markdown reads
    for (const q of domain100) {
      assert.ok(!/SELECT\s+\*/i.test(q.sql), `unexpected SELECT * in: ${q.sql}`)
      assert.ok(!/body_markdown/i.test(q.sql), `unexpected body_markdown read in: ${q.sql}`)
    }

    // Verify all 4 domain queries use indexes (no full table SCAN)
    for (const q of domain100) {
      const planLines = explainQueryPlan(db100, q.sql, q.params)
      for (const line of planLines) {
        assert.ok(!/\bSCAN\b/i.test(line), `unexpected full table scan "${line}" for SQL: ${q.sql}`)
      }
    }
  } finally {
    db10.close()
    db100.close()
  }
})

test('listAuthorizedDiffRoots remains compatible when plan_artifact table is absent', () => {
  const db = openStore(':memory:')
  try {
    const { planId } = seedPlan(db, {
      slug: 'legacy-no-artifact',
      initiator: 'alice',
      ticketCount: 1,
      reportsPerTicket: 1,
    })
    db.exec('DROP TABLE plan_artifact')

    const queries = createClientApiQueries(db, () => [])
    const roots = queries
      .listAuthorizedDiffRoots({ login: 'alice', admin: false }, { planId })
      .sort()
    assert.deepEqual(roots, [
      '/tmp/legacy-no-artifact/rep-repo-0',
      '/tmp/legacy-no-artifact/ws-repo',
    ])
  } finally {
    db.close()
  }
})

test('listNonProgressReportDiffTargetsForPlan and ForTicket return targets ordered by report id ASC', () => {
  const db = openStore(':memory:')
  try {
    const planId = insertPlan(db, {
      sessionId: 'sess-order',
      slug: 'order-check',
      title: 'Order Check',
      summary: 'Test deterministic report ordering',
      bodyMarkdown: '',
      status: 1,
      projectId: null,
      projectName: null,
      authorRole: null,
      orchestratorRoleId: null,
      orchestratorRole: null,
      planningTicketId: null,
      initiator: 'alice',
      syncToProjectFile: false,
      createdAt: 1000,
      updatedAt: 1000,
    })

    const insertTicket = db.prepare(
      'INSERT INTO ticket (id, short_name, channel, mandate, placement, plan_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    )
    insertTicket.run('T-b', 'T-b', 'cli', '{}', '{"initiator":"alice"}', planId, 1001)
    insertTicket.run('T-a', 'T-a', 'cli', '{}', '{"initiator":"alice"}', planId, 1002)

    const insertReport = db.prepare(
      'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
    )
    // Interleave reports across tickets to ensure ORDER BY r.id ASC controls output order
    insertReport.run(
      'T-b',
      'A-1',
      'ready',
      JSON.stringify({ diffTargets: [{ repoPath: '/tmp/order/first', scope: 'working' }] }),
      2000,
    )
    insertReport.run(
      'T-a',
      'A-2',
      'ready',
      JSON.stringify({ diffTargets: [{ repoPath: '/tmp/order/second', scope: 'working' }] }),
      2001,
    )
    insertReport.run(
      'T-b',
      'A-3',
      'ready',
      JSON.stringify({ diffTargets: [{ repoPath: '/tmp/order/third', scope: 'working' }] }),
      2002,
    )

    assert.deepEqual(
      listNonProgressReportDiffTargetsForPlan(db, planId).map((t) => t.repoPath),
      ['/tmp/order/first', '/tmp/order/second', '/tmp/order/third'],
    )
    assert.deepEqual(
      listNonProgressReportDiffTargetsForTicket(db, 'T-b').map((t) => t.repoPath),
      ['/tmp/order/first', '/tmp/order/third'],
    )
  } finally {
    db.close()
  }
})
