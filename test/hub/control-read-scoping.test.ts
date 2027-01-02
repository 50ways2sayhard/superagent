// Regression tests for scoped control-plane reads and batched lastActiveAt lookups:
// - TicketView wire contract stays unchanged (no lastActiveAt field exposed on /api/v1/tickets)
// - Exact parity between control-plane lastActiveAt and getTicketLastActiveAt (distinct from updatedAt)
// - Zero per-ticket getTicketLastActiveAt queries in projects(get), tickets(search/get), status(overview)
// - Zero per-ticket getTicketInitiator queries in non-admin projects, roles, tickets(search),
//   status(overview), status(usage), files, and ui reads
// - files() and ui() skip listVisibleTickets when caller is admin or scratchRoot is unset
// - Exact canAccessTicket semantics for admin, trimmed non-admin, whitespace-only login, and
//   status(overview) healthItems filtering
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import { inspector } from '../../src/hub/inspect/index.ts'
import { createControlEngine } from '../../src/hub/control/engine.ts'
import { createProposalStore } from '../../src/hub/control/proposals.ts'
import { insertTriggerRow } from '../../src/hub/repos/triggers.ts'
import { upsertUserToken } from '../../src/hub/repos/users.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'

function referenceTicketLastActiveAt(db: Db, ticketId: string): number {
  const row = db
    .prepare(
      `SELECT COALESCE((SELECT MAX(j.at) FROM journal j WHERE j.ticket_id = t.id), t.created_at) AS last_at
         FROM ticket t WHERE t.id = ?`,
    )
    .get(ticketId) as { last_at: number } | undefined
  return row?.last_at ?? 0
}

interface CapturedSql {
  sql: string
  params: unknown[]
}

async function captureSql<T>(
  db: Db,
  fn: () => Promise<T> | T,
): Promise<{ result: T; queries: CapturedSql[] }> {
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
    const result = await fn()
    return { result, queries }
  } finally {
    db.prepare = origPrepare
  }
}

function countLastActiveQueries(queries: readonly CapturedSql[]): number {
  return queries.filter((q) =>
    q.sql.includes('SELECT MAX(j.at) FROM journal j WHERE j.ticket_id = t.id'),
  ).length
}

function countInitiatorQueries(queries: readonly CapturedSql[]): number {
  return queries.filter((q) => q.sql.trim() === 'SELECT placement FROM ticket WHERE id = ?').length
}

function addTrigger(db: Db, id: string, login: string, at: number): void {
  insertTriggerRow(db, {
    id,
    threadId: `gui:${login}`,
    trigger: {
      id,
      source: 'gui',
      kind: 'message',
      threadId: `gui:${login}`,
      threadUrl: `gui://${login}`,
      guidance: '',
      actor: { login, human: true },
      addressed: 'direct',
      text: 'control read',
      channel: { source: 'gui' },
      meta: {},
    },
    disposition: 'queued',
    reason: null,
    receivedAt: at,
  })
}

function seedFixture(t: { after: (fn: () => void) => void }, opts?: { withScratchRoot?: boolean }) {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const rootDir = mkdtempSync(join(tmpdir(), 'sa-control-scope-'))
  const projDir = join(rootDir, 'project-0')
  const scratchRoot = join(rootDir, 'scratch')
  mkdirSync(projDir, { recursive: true })
  mkdirSync(join(scratchRoot, 'alice-scratch'), { recursive: true })
  mkdirSync(join(scratchRoot, 'bob-scratch'), { recursive: true })
  writeFileSync(join(scratchRoot, 'alice-scratch', 'notes.txt'), 'alice file\n')
  writeFileSync(join(scratchRoot, 'bob-scratch', 'notes.txt'), 'bob file\n')
  t.after(() => {
    db.close()
    rmSync(rootDir, { recursive: true, force: true })
  })

  upsertUserToken(db, { login: 'admin', tokenHash: 'hash-admin', admin: true, createdAt: now })
  upsertUserToken(db, { login: 'alice', tokenHash: 'hash-alice', admin: false, createdAt: now })
  upsertUserToken(db, { login: '   ', tokenHash: 'hash-blank', admin: false, createdAt: now })

  addTrigger(db, 'tr-admin', 'admin', now)
  addTrigger(db, 'tr-alice', 'alice', now)
  addTrigger(db, 'tr-blank', '   ', now)

  const insTicket = db.prepare(
    `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, created_at)
     VALUES (?, ?, ?, ?, '[]', ?, ?, ?, ?)`,
  )
  const insAssign = db.prepare(
    `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, created_at)
     VALUES (?, ?, ?, 'work', 'do work', '[]', NULL, 1, 1, ?)`,
  )
  const insJournal = db.prepare(
    'INSERT INTO journal (at, kind, ticket_id, data) VALUES (?, ?, ?, ?)',
  )

  // 1. T-NO-JOURNAL: alice, no journal entries -> lastActiveAt === createdAt
  insTicket.run(
    'T-NO-JOURNAL',
    'no-journal',
    JSON.stringify({ title: 'No journal' }),
    JSON.stringify({ source: 'gui', threadId: 'gui:alice' }),
    null,
    null,
    JSON.stringify({ project: 'project-0', role: 'coder', initiator: 'alice' }),
    now + 1_000,
  )

  // 2. T-ASSIGN-NEWER: alice (padded initiator), journal at +2_000, assignment at +9_000
  //    updatedAt === now + 9_000, but lastActiveAt MUST equal now + 2_000 (not updatedAt)
  insTicket.run(
    'T-ASSIGN-NEWER',
    'assign-newer',
    JSON.stringify({ title: 'Assign newer' }),
    JSON.stringify({ source: 'gui', threadId: 'gui:alice' }),
    null,
    null,
    JSON.stringify({ project: 'project-0', role: 'coder', initiator: ' alice ' }),
    now + 1_500,
  )
  insJournal.run(now + 2_000, 'note', 'T-ASSIGN-NEWER', '{}')
  insAssign.run('A-1', 'T-ASSIGN-NEWER', 'running', now + 9_000)

  // 3. T-ARCHIVED-NEWER: alice, journal at +3_000, archived at +12_000
  //    updatedAt === now + 12_000, but lastActiveAt MUST equal now + 3_000 (not updatedAt)
  insTicket.run(
    'T-ARCHIVED-NEWER',
    'archived-newer',
    JSON.stringify({ title: 'Archived newer' }),
    JSON.stringify({ source: 'gui', threadId: 'gui:alice' }),
    JSON.stringify({ reason: 'done' }),
    JSON.stringify({ by: 'admin', at: now + 12_000 }),
    JSON.stringify({ project: 'project-0', role: 'coder', initiator: 'alice' }),
    now + 1_200,
  )
  insJournal.run(now + 3_000, 'note', 'T-ARCHIVED-NEWER', '{}')

  // 4. T-ALICE-SCRATCH: unaffiliated ticket for alice scratch root access
  insTicket.run(
    'T-ALICE-SCRATCH',
    'alice-scratch',
    JSON.stringify({ title: 'Alice scratch' }),
    JSON.stringify({ source: 'gui', threadId: 'gui:alice' }),
    null,
    null,
    JSON.stringify({ role: 'coder', initiator: 'alice' }),
    now + 4_000,
  )

  // 5. T-BOB-SCRATCH: unaffiliated ticket for bob (must NOT be visible to alice)
  insTicket.run(
    'T-BOB-SCRATCH',
    'bob-scratch',
    JSON.stringify({ title: 'Bob scratch' }),
    JSON.stringify({ source: 'gui', threadId: 'gui:bob' }),
    null,
    null,
    JSON.stringify({ role: 'coder', initiator: 'bob' }),
    now + 4_500,
  )

  // 6. Bulk bob tickets in project-0 so sorting and filtering exercise real volume
  for (let i = 0; i < 30; i++) {
    const tid = `T-BOB-${String(i).padStart(2, '0')}`
    const createdAt = now + 100 + i * 10
    insTicket.run(
      tid,
      `bob-${i}`,
      JSON.stringify({ title: `Bob ticket ${i}` }),
      JSON.stringify({ source: 'gui', threadId: `gui:bob:${i}` }),
      null,
      null,
      JSON.stringify({ project: 'project-0', role: 'coder', initiator: 'bob' }),
      createdAt,
    )
    insJournal.run(now + 5_000 + ((i * 7) % 30) * 100, 'note', tid, '{}')
  }

  // Seed dead effects for status(overview) healthItems filtering (alice, bob, orphan, global)
  const insEffect = db.prepare(
    `INSERT INTO effect (kind, payload, attempts, next_at, done, last_error)
     VALUES ('notify', ?, 3, ?, -1, 'boom')`,
  )
  insEffect.run(JSON.stringify({ ticketId: 'T-ASSIGN-NEWER' }), now + 20_000)
  insEffect.run(JSON.stringify({ ticketId: 'T-BOB-00' }), now + 20_000)
  insEffect.run(JSON.stringify({ ticketId: 'T-ORPHAN-MISSING' }), now + 20_000)
  insEffect.run(JSON.stringify({}), now + 20_000)

  const c = {
    db,
    now: () => now + 30_000,
    projects: [
      { id: 'p0', name: 'project-0', kind: 'local' as const, path: projDir, ownerRole: 'coder' },
    ],
    roles: [
      {
        name: 'coder',
        prompt: 'Write TypeScript.',
        model: { provider: { name: 'anthropic', kind: 'approved_saas' as const }, modelId: 'm' },
        workers: [],
        collaboration: 'solo' as const,
      },
    ],
    settings: {},
    executor: {
      profiles: [],
      ...(opts?.withScratchRoot === false ? {} : { scratchRoot }),
    },
    allowlist: new Set(['admin', 'alice', 'bob']),
  } as unknown as Ctx

  const inspect = inspector(c)
  const engine = createControlEngine(c, {
    inspect,
    proposals: createProposalStore(c),
    listCronJobs: () => [],
    getMainSessionModel: () => null,
    getAutoArchiveDays: () => 0,
    listSkills: () => [],
    readSkillFile: async () => null,
  })

  return { db, now, c, inspect, engine, scratchRoot }
}

test('control-plane lastActiveAt matches getTicketLastActiveAt without expanding TicketView', async (t) => {
  const { db, now, inspect, engine } = seedFixture(t)

  const batchViews = inspect.tickets({ includeArchived: true })
  const byId = new Map(batchViews.map((v) => [v.id, v]))

  // TicketView wire contract must not expose lastActiveAt
  for (const id of ['T-NO-JOURNAL', 'T-ASSIGN-NEWER', 'T-ARCHIVED-NEWER', 'T-BOB-00']) {
    const batchView = byId.get(id)
    const singleView = inspect.ticket(id)
    assert.ok(batchView, `batch view missing for ${id}`)
    assert.ok(singleView, `single view missing for ${id}`)
    assert.equal(
      'lastActiveAt' in batchView,
      false,
      `batch TicketView must not expose lastActiveAt`,
    )
    assert.equal(
      'lastActiveAt' in singleView,
      false,
      `single TicketView must not expose lastActiveAt`,
    )
  }

  // Control-plane tickets(search) and tickets(diagnostics) compute lastActiveAt matching
  // getTicketLastActiveAt even when assignment or archive timestamp is newer than latest journal
  const searchRes = await engine.tickets('tr-admin', {
    action: 'search',
    phaseGroup: 'all',
    limit: 50,
  })
  assert.equal(searchRes.ok, true)
  const searchById = new Map(
    (searchRes.items as { id: string; lastActiveAt?: number }[]).map((x) => [x.id, x]),
  )

  for (const id of ['T-NO-JOURNAL', 'T-ASSIGN-NEWER', 'T-ARCHIVED-NEWER', 'T-BOB-00']) {
    const expected = referenceTicketLastActiveAt(db, id)
    assert.equal(
      searchById.get(id)?.lastActiveAt,
      expected,
      `tickets(search) lastActiveAt mismatch for ${id}`,
    )
    const diagRes = await engine.tickets('tr-admin', { action: 'diagnostics', ticketId: id })
    assert.equal(diagRes.ok, true)
    assert.equal(
      (diagRes.ticket as { lastActiveAt?: number }).lastActiveAt,
      expected,
      `tickets(diagnostics) lastActiveAt mismatch for ${id}`,
    )
  }

  // Verify lastActiveAt is distinct from updatedAt when assignment or archive is newer than journal
  const assignNewerView = byId.get('T-ASSIGN-NEWER')!
  assert.equal(searchById.get('T-ASSIGN-NEWER')!.lastActiveAt, now + 2_000)
  assert.equal(assignNewerView.updatedAt, now + 9_000)

  const archivedNewerView = byId.get('T-ARCHIVED-NEWER')!
  assert.equal(searchById.get('T-ARCHIVED-NEWER')!.lastActiveAt, now + 3_000)
  assert.equal(archivedNewerView.updatedAt, now + 12_000)
})

test('projects(get), tickets(search), and status(overview) execute 0 getTicketLastActiveAt queries', async (t) => {
  const { db, engine } = seedFixture(t)

  const projRes = await captureSql(db, () =>
    engine.projects('tr-admin', { action: 'get', name: 'project-0' }),
  )
  assert.equal(projRes.result.ok, true)
  assert.equal(
    countLastActiveQueries(projRes.queries),
    0,
    'projects(get) must not issue per-ticket getTicketLastActiveAt queries',
  )
  const recentIds = (
    projRes.result.project as { recentTickets: { id: string }[] }
  ).recentTickets.map((x) => x.id)
  const recentLastActive = recentIds.map((id) => referenceTicketLastActiveAt(db, id))
  for (let i = 1; i < recentLastActive.length; i++) {
    assert.ok(
      recentLastActive[i - 1]! >= recentLastActive[i]!,
      `projects(get) recentTickets not sorted descending by lastActiveAt at index ${i}`,
    )
  }

  const searchRes = await captureSql(db, () =>
    engine.tickets('tr-admin', { action: 'search', phaseGroup: 'all', limit: 50 }),
  )
  assert.equal(searchRes.result.ok, true)
  assert.equal(
    countLastActiveQueries(searchRes.queries),
    0,
    'tickets(search) must not issue per-ticket getTicketLastActiveAt queries',
  )
  const searchItems = searchRes.result.items as { id: string; lastActiveAt?: number }[]
  assert.ok(searchItems.length >= 30)
  for (const item of searchItems) {
    assert.equal(item.lastActiveAt, referenceTicketLastActiveAt(db, item.id))
  }

  const overviewRes = await captureSql(db, () => engine.status('tr-admin', { action: 'overview' }))
  assert.equal(overviewRes.result.ok, true)
  assert.equal(
    countLastActiveQueries(overviewRes.queries),
    0,
    'status(overview) must not issue per-ticket getTicketLastActiveAt queries',
  )
  const working = overviewRes.result.working as { id: string; lastActiveAt?: number }[]
  assert.ok(working.length >= 1)
  for (const item of working) {
    assert.equal(item.lastActiveAt, referenceTicketLastActiveAt(db, item.id))
  }
})

test('non-admin control-plane collection reads execute 0 getTicketInitiator queries and preserve access semantics', async (t) => {
  const { db, engine, scratchRoot } = seedFixture(t)

  const checks: {
    name: string
    run: () => Promise<Record<string, unknown>> | Record<string, unknown>
  }[] = [
    { name: 'projects(list)', run: () => engine.projects('tr-alice', { action: 'list' }) },
    {
      name: 'projects(get)',
      run: () => engine.projects('tr-alice', { action: 'get', name: 'project-0' }),
    },
    { name: 'roles(list)', run: () => engine.roles('tr-alice', { action: 'list' }) },
    { name: 'roles(get)', run: () => engine.roles('tr-alice', { action: 'get', name: 'coder' }) },
    {
      name: 'tickets(search)',
      run: () => engine.tickets('tr-alice', { action: 'search', phaseGroup: 'all', limit: 50 }),
    },
    { name: 'status(overview)', run: () => engine.status('tr-alice', { action: 'overview' }) },
    { name: 'status(usage)', run: () => engine.status('tr-alice', { action: 'usage' }) },
    {
      name: 'files(list_dir)',
      run: () =>
        engine.files('tr-alice', {
          action: 'list_dir',
          path: join(scratchRoot, 'alice-scratch'),
        }),
    },
    {
      name: 'ui(navigate)',
      run: () => engine.ui('tr-alice', { action: 'navigate', section: 'board' }),
    },
  ]

  const results = new Map<string, Record<string, unknown>>()
  for (const check of checks) {
    const { result, queries } = await captureSql(db, check.run)
    assert.equal(result.ok, true, `${check.name} failed: ${JSON.stringify(result)}`)
    assert.equal(
      countInitiatorQueries(queries),
      0,
      `${check.name} must not issue per-ticket getTicketInitiator queries`,
    )
    assert.equal(
      countLastActiveQueries(queries),
      0,
      `${check.name} must not issue per-ticket getTicketLastActiveAt queries`,
    )
    results.set(check.name, result)
  }

  // Alice sees her own tickets (including whitespace-padded initiator ' alice ') and none of Bob's
  const searchIds = new Set(
    (results.get('tickets(search)')!.items as { id: string }[]).map((x) => x.id),
  )
  assert.deepEqual([...searchIds].sort(), [
    'T-ALICE-SCRATCH',
    'T-ARCHIVED-NEWER',
    'T-ASSIGN-NEWER',
    'T-NO-JOURNAL',
  ])

  // status(overview) healthItems for non-admin includes alice's ticket + global (no ticketId),
  // excluding bob's ticket and missing/orphan ticketId
  const aliceHealth = results.get('status(overview)')!.healthItems as {
    kind: string
    ticketId?: string
  }[]
  assert.deepEqual(
    aliceHealth
      .filter((h) => h.kind === 'effect_gave_up')
      .map((h) => h.ticketId ?? null)
      .sort(),
    ['T-ASSIGN-NEWER', null],
  )
  assert.ok(
    aliceHealth.every((h) => !h.ticketId || h.ticketId === 'T-ASSIGN-NEWER'),
    'non-admin must never see health items for other users or missing tickets',
  )

  // Admin status(overview) sees all 4 dead-effect health items (including bob's and orphan)
  const adminOverview = await engine.status('tr-admin', { action: 'overview' })
  const adminDeadEffects = (
    adminOverview.healthItems as { kind: string; ticketId?: string }[]
  ).filter((h) => h.kind === 'effect_gave_up')
  assert.equal(adminDeadEffects.length, 4)

  // Non-admin files handler blocks access to Bob's scratch dir without per-ticket initiator queries
  const bobFileRes = await captureSql(db, () =>
    engine.files('tr-alice', {
      action: 'list_dir',
      path: join(scratchRoot, 'bob-scratch'),
    }),
  )
  assert.equal(bobFileRes.result.ok, false)
  assert.equal(countInitiatorQueries(bobFileRes.queries), 0)

  // Whitespace-only non-admin login sees 0 tickets and only global health items
  const blankSearch = await captureSql(db, () =>
    engine.tickets('tr-blank', { action: 'search', phaseGroup: 'all' }),
  )
  assert.equal(blankSearch.result.ok, true)
  assert.equal((blankSearch.result.items as unknown[]).length, 0)
  assert.equal(countInitiatorQueries(blankSearch.queries), 0)

  const blankOverview = await captureSql(db, () =>
    engine.status('tr-blank', { action: 'overview' }),
  )
  assert.equal(blankOverview.result.ok, true)
  assert.equal((blankOverview.result.working as unknown[]).length, 0)
  assert.deepEqual(
    (blankOverview.result.healthItems as { ticketId?: string }[]).map((h) => h.ticketId ?? null),
    [null],
  )

  // Single-ticket checks still enforce canAccessTicket (allowed for alice, 403 for bob)
  const ownGet = await engine.tickets('tr-alice', { action: 'get', ticketId: 'T-ASSIGN-NEWER' })
  assert.equal(ownGet.ok, true)
  const otherGet = await engine.tickets('tr-alice', { action: 'get', ticketId: 'T-BOB-00' })
  assert.equal(otherGet.ok, false)
  assert.equal(otherGet.status, 403)
  const otherUsage = await engine.status('tr-alice', { action: 'usage', ticketId: 'T-BOB-00' })
  assert.equal(otherUsage.ok, false)
  assert.equal(otherUsage.status, 403)
})

test('files() and ui() skip listVisibleTickets for admin callers or when scratchRoot is unset', async (t) => {
  const { db, engine, scratchRoot } = seedFixture(t)
  const countTicketTableScans = (queries: readonly CapturedSql[]) =>
    queries.filter((q) => /\bFROM ticket\b/i.test(q.sql)).length

  // Admin caller: allowedFileRootsFor uses scratchRoot directly without scanning tickets
  const adminFiles = await captureSql(db, () =>
    engine.files('tr-admin', {
      action: 'list_dir',
      path: join(scratchRoot, 'alice-scratch'),
    }),
  )
  assert.equal(adminFiles.result.ok, true)
  assert.equal(
    countTicketTableScans(adminFiles.queries),
    0,
    'admin files() must skip listVisibleTickets',
  )

  const adminUi = await captureSql(db, () =>
    engine.ui('tr-admin', { action: 'navigate', section: 'board' }),
  )
  assert.equal(adminUi.result.ok, true)
  assert.equal(countTicketTableScans(adminUi.queries), 0, 'admin ui() must skip listVisibleTickets')

  // Non-admin caller when scratchRoot is unset: no ticket scratch roots exist, so skip ticket scan
  const noScratch = seedFixture(t, { withScratchRoot: false })
  const nonAdminUiNoScratch = await captureSql(noScratch.db, () =>
    noScratch.engine.ui('tr-alice', { action: 'navigate', section: 'board' }),
  )
  assert.equal(nonAdminUiNoScratch.result.ok, true)
  assert.equal(
    countTicketTableScans(nonAdminUiNoScratch.queries),
    0,
    'non-admin ui() without scratchRoot must skip listVisibleTickets',
  )

  const nonAdminFilesNoScratch = await captureSql(noScratch.db, () =>
    noScratch.engine.files('tr-alice', {
      action: 'list_dir',
      project: 'project-0',
    }),
  )
  assert.equal(nonAdminFilesNoScratch.result.ok, true)
  assert.equal(
    countTicketTableScans(nonAdminFilesNoScratch.queries),
    0,
    'non-admin files() without scratchRoot must skip listVisibleTickets',
  )
})
