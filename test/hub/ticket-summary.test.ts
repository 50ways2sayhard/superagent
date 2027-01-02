import assert from 'node:assert/strict'
import { join } from 'node:path'
import { test } from 'node:test'
import { openStore, tx, type Db } from '../../src/hub/store/db.ts'
import {
  insertActivity,
  insertAssignmentWithDepth,
  listLatestAssignmentSummariesByTicket,
  listTicketActivitySummaries,
  markAssignmentEnded,
  markAssignmentRunning,
} from '../../src/hub/repos/assignments.ts'
import {
  listLatestStartedAssigneesByTicket,
  maxJournalAtByTicket,
} from '../../src/hub/repos/journal.ts'
import { listTicketBoardRowsByLifecycle } from '../../src/hub/repos/tickets.ts'
import { ticket, tickets } from '../../src/hub/inspect/views.ts'
import { tempDir } from '../support/tmp.ts'

function capturePreparedSqls<T>(db: Db, fn: () => T): { result: T; sqls: string[] } {
  const sqls: string[] = []
  const orig = db.prepare.bind(db)
  db.prepare = ((...args: Parameters<Db['prepare']>) => {
    sqls.push(String(args[0]))
    return orig(...args)
  }) as Db['prepare']
  try {
    return { result: fn(), sqls }
  } finally {
    db.prepare = orig
  }
}

function explainPlan(db: Db, sql: string, params: (string | number)[] = []): string[] {
  const rows = db.prepare(`EXPLAIN QUERY PLAN ${sql}`).all(...params) as { detail: string }[]
  return rows.map((r) => r.detail)
}

function insertTicket(db: Db, id: string, createdAt: number, archived = false): void {
  db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
  ).run(
    id,
    id.toLowerCase(),
    JSON.stringify({ triggerId: `tr-${id}` }),
    JSON.stringify({ source: 'cli', thread: `cli:${id}` }),
    '[]',
    archived ? JSON.stringify({ reason: 'done' }) : null,
    archived ? JSON.stringify({ by: 'alice', at: createdAt + 100 }) : null,
    JSON.stringify({
      capability: 'default',
      dataClass: 'internal',
      initiator: 'alice',
      source: 'cli',
    }),
    createdAt,
  )
}

function referenceActivitySummaries(db: Db) {
  const rows = db
    .prepare(
      `SELECT a.ticket_id, a.id, a.assignment_id, a.kind, a.text, a.meta, a.at, stats.cnt
         FROM (
           SELECT ticket_id, MAX(id) AS max_id, COUNT(*) AS cnt
             FROM activity
            GROUP BY ticket_id
         ) stats
         JOIN activity a ON a.id = stats.max_id`,
    )
    .all() as {
    ticket_id: string
    id: number
    assignment_id: string
    kind: string
    text: string
    meta: string | null
    at: number
    cnt: number
  }[]
  const map = new Map<string, { id: number; text: string; meta: string | null; count: number }>()
  for (const r of rows) {
    map.set(r.ticket_id, { id: r.id, text: r.text, meta: r.meta, count: r.cnt })
  }
  return map
}

function referenceLatestAssignments(db: Db) {
  const rows = db
    .prepare(
      `SELECT id, ticket_id, status, role, ended_reason, failure, created_at
         FROM (
           SELECT id, ticket_id, status, role, ended_reason, failure, created_at,
                  ROW_NUMBER() OVER (PARTITION BY ticket_id ORDER BY created_at DESC, rowid DESC) AS rn
             FROM assignment
         )
        WHERE rn = 1`,
    )
    .all() as {
    id: string
    ticket_id: string
    status: string
    role: string
    ended_reason: string | null
    failure: string | null
    created_at: number
  }[]
  const map = new Map<
    string,
    {
      id: string
      status: string
      role: string
      endedReason: string | null
      failure: string | null
      createdAt: number
    }
  >()
  for (const r of rows) {
    map.set(r.ticket_id, {
      id: r.id,
      status: r.status,
      role: r.role,
      endedReason: r.ended_reason,
      failure: r.failure,
      createdAt: r.created_at,
    })
  }
  return map
}

test('EXPLAIN QUERY PLAN for unscoped and scoped summary queries scans ticket_summary and never scans activity or assignment', () => {
  const db = openStore(':memory:')
  try {
    tx(db, () => {
      for (let i = 1; i <= 10; i++) {
        const tid = `T-${i}`
        insertTicket(db, tid, 1_000 + i, i <= 5)
        insertAssignmentWithDepth(db, {
          id: `A-${i}-1`,
          ticketId: tid,
          role: 'work',
          prompt: 'work',
          context: [],
          attempt: 1,
          createdAt: 2_000 + i,
          depth: 0,
        })
        insertActivity(db, {
          ticketId: tid,
          assignmentId: `A-${i}-1`,
          kind: 'text',
          text: `step ${i}`,
          at: 3_000 + i,
        })
      }
    })

    const unscopedAct = capturePreparedSqls(db, () => listTicketActivitySummaries(db, undefined))
    assert.equal(unscopedAct.sqls.length, 1)
    const unscopedActPlan = explainPlan(db, unscopedAct.sqls[0]!)
    assert.ok(
      unscopedActPlan.some((d) => /\bSCAN s\b/.test(d)),
      `expected SCAN on ticket_summary alias s, got: ${unscopedActPlan.join(' | ')}`,
    )
    assert.ok(
      unscopedActPlan.some((d) => /SEARCH a USING INTEGER PRIMARY KEY/.test(d)),
      `expected primary-key SEARCH on activity, got: ${unscopedActPlan.join(' | ')}`,
    )
    assert.equal(
      unscopedActPlan.some((d) => /\bSCAN (?:activity|a)\b/.test(d)),
      false,
      `unscoped activity summary must not scan activity, got: ${unscopedActPlan.join(' | ')}`,
    )

    const unscopedAsg = capturePreparedSqls(db, () =>
      listLatestAssignmentSummariesByTicket(db, undefined),
    )
    assert.equal(unscopedAsg.sqls.length, 1)
    const unscopedAsgPlan = explainPlan(db, unscopedAsg.sqls[0]!)
    assert.ok(
      unscopedAsgPlan.some((d) => /\bSCAN s\b/.test(d)),
      `expected SCAN on ticket_summary alias s, got: ${unscopedAsgPlan.join(' | ')}`,
    )
    assert.ok(
      unscopedAsgPlan.some((d) => /SEARCH asg USING INDEX sqlite_autoindex_assignment_1/.test(d)),
      `expected primary-key SEARCH on assignment, got: ${unscopedAsgPlan.join(' | ')}`,
    )
    assert.equal(
      unscopedAsgPlan.some((d) => /\bSCAN (?:assignment|asg)\b/.test(d)),
      false,
      `unscoped assignment summary must not scan assignment, got: ${unscopedAsgPlan.join(' | ')}`,
    )

    const scopedAct = capturePreparedSqls(db, () => listTicketActivitySummaries(db, ['T-1', 'T-2']))
    const scopedActPlan = explainPlan(db, scopedAct.sqls[0]!, ['T-1', 'T-2'])
    assert.equal(
      scopedActPlan.some((d) => /\bSCAN\b/.test(d)),
      false,
      `scoped activity summary must not scan any table, got: ${scopedActPlan.join(' | ')}`,
    )

    const scopedAsg = capturePreparedSqls(db, () =>
      listLatestAssignmentSummariesByTicket(db, ['T-1', 'T-2']),
    )
    const scopedAsgPlan = explainPlan(db, scopedAsg.sqls[0]!, ['T-1', 'T-2'])
    assert.equal(
      scopedAsgPlan.some((d) => /\bSCAN\b/.test(d)),
      false,
      `scoped assignment summary must not scan any table, got: ${scopedAsgPlan.join(' | ')}`,
    )
  } finally {
    db.close()
  }
})

test('ticket_summary maintains parity across inserts, in-place meta/status updates, tie-breaking, out-of-order timestamps, and orphan rows', () => {
  const db = openStore(':memory:')
  try {
    tx(db, () => {
      insertTicket(db, 'T-normal', 1_000, false)
      insertTicket(db, 'T-tie', 1_001, false)
      insertTicket(db, 'T-ooo', 1_002, true)
      insertTicket(db, 'T-act-only', 1_003, false)
      insertTicket(db, 'T-asg-only', 1_004, false)
      insertTicket(db, 'T-empty', 1_005, false)

      // T-normal: multiple assignments + status transitions + multiple activities + meta update
      insertAssignmentWithDepth(db, {
        id: 'A-norm-1',
        ticketId: 'T-normal',
        role: 'work',
        prompt: 'first',
        context: [],
        attempt: 1,
        createdAt: 2_000,
        depth: 0,
      })
      markAssignmentEnded(db, 'A-norm-1', 'done', null)
      insertAssignmentWithDepth(db, {
        id: 'A-norm-2',
        ticketId: 'T-normal',
        role: 'review',
        prompt: 'second',
        context: [],
        attempt: 1,
        createdAt: 2_500,
        depth: 0,
      })
      markAssignmentRunning(db, 'A-norm-2', 'sess-norm-2')

      insertActivity(db, {
        ticketId: 'T-normal',
        assignmentId: 'A-norm-1',
        kind: 'text',
        text: 'initial',
        at: 3_000,
      })
      const latestAct = insertActivity(db, {
        ticketId: 'T-normal',
        assignmentId: 'A-norm-2',
        kind: 'tool',
        text: 'running bash',
        meta: {
          tool: 'bash',
          status: 'running',
          inputSummary: 'echo hi',
          output: 'hi',
          thinkingText: 'secret',
        },
        at: 3_100,
      })
      // In-place activity meta update (same pattern as updateActivityMeta)
      db.prepare('UPDATE activity SET meta = ? WHERE id = ?').run(
        JSON.stringify({
          tool: 'bash',
          status: 'ok',
          inputSummary: 'echo hi',
          output: 'hi',
          thinkingText: 'secret',
        }),
        latestAct.id,
      )

      // T-tie: equal created_at tie-breaking -> higher rowid wins
      insertAssignmentWithDepth(db, {
        id: 'A-tie-1',
        ticketId: 'T-tie',
        role: 'work',
        prompt: 'tie 1',
        context: [],
        attempt: 1,
        createdAt: 4_000,
        depth: 0,
      })
      insertAssignmentWithDepth(db, {
        id: 'A-tie-2',
        ticketId: 'T-tie',
        role: 'review',
        prompt: 'tie 2',
        context: [],
        attempt: 1,
        createdAt: 4_000,
        depth: 0,
      })
      markAssignmentEnded(db, 'A-tie-2', 'failed', JSON.stringify({ error: 'boom' }))

      // T-ooo: out-of-order created_at insert must NOT overwrite newer assignment
      insertAssignmentWithDepth(db, {
        id: 'A-ooo-newer',
        ticketId: 'T-ooo',
        role: 'work',
        prompt: 'newer',
        context: [],
        attempt: 1,
        createdAt: 5_000,
        depth: 0,
      })
      insertAssignmentWithDepth(db, {
        id: 'A-ooo-older',
        ticketId: 'T-ooo',
        role: 'review',
        prompt: 'older',
        context: [],
        attempt: 1,
        createdAt: 4_500,
        depth: 0,
      })

      // T-act-only: activity without assignment
      insertActivity(db, {
        ticketId: 'T-act-only',
        assignmentId: 'A-none',
        kind: 'text',
        text: 'only activity',
        at: 6_000,
      })

      // T-asg-only: assignment without activity
      insertAssignmentWithDepth(db, {
        id: 'A-asg-only',
        ticketId: 'T-asg-only',
        role: 'work',
        prompt: 'only assignment',
        context: [],
        attempt: 1,
        createdAt: 6_500,
        depth: 0,
      })

      // Orphan rows (no matching row in ticket table) must succeed without FK errors
      insertAssignmentWithDepth(db, {
        id: 'A-orphan',
        ticketId: 'T-orphan',
        role: 'work',
        prompt: 'orphan',
        context: [],
        attempt: 1,
        createdAt: 7_000,
        depth: 0,
      })
      insertActivity(db, {
        ticketId: 'T-orphan',
        assignmentId: 'A-orphan',
        kind: 'text',
        text: 'orphan step',
        at: 7_100,
      })
    })

    // Verify activity summary parity
    const refAct = referenceActivitySummaries(db)
    const unscopedAct = listTicketActivitySummaries(db, undefined)
    const allIds = ['T-normal', 'T-tie', 'T-ooo', 'T-act-only', 'T-asg-only', 'T-empty', 'T-orphan']
    const scopedAct = listTicketActivitySummaries(db, allIds)

    assert.equal(unscopedAct.size, refAct.size)
    assert.deepStrictEqual(unscopedAct, scopedAct)
    for (const [tid, expected] of refAct) {
      const got = unscopedAct.get(tid)
      assert.ok(got, `missing activity summary for ${tid}`)
      assert.equal(got.count, expected.count)
      assert.equal(got.latest.id, expected.id)
      assert.equal(got.latest.text, expected.text)
      assert.deepStrictEqual(listTicketActivitySummaries(db, tid).get(tid), got)
    }
    assert.equal(unscopedAct.has('T-asg-only'), false)
    assert.equal(unscopedAct.has('T-empty'), false)

    // Verify in-place meta update and slimMeta stripping
    const normAct = unscopedAct.get('T-normal')!
    assert.equal(normAct.count, 2)
    assert.deepStrictEqual(normAct.latest.meta, { tool: 'bash', status: 'ok' })

    // Verify assignment summary parity
    const refAsg = referenceLatestAssignments(db)
    const unscopedAsg = listLatestAssignmentSummariesByTicket(db, undefined)
    const scopedAsg = listLatestAssignmentSummariesByTicket(db, allIds)

    assert.deepStrictEqual(unscopedAsg, refAsg)
    assert.deepStrictEqual(scopedAsg, refAsg)
    assert.equal(unscopedAsg.get('T-normal')?.status, 'running')
    assert.equal(unscopedAsg.get('T-tie')?.id, 'A-tie-2')
    assert.equal(unscopedAsg.get('T-tie')?.endedReason, 'failed')
    assert.equal(unscopedAsg.get('T-ooo')?.id, 'A-ooo-newer')
    assert.equal(unscopedAsg.has('T-act-only'), false)
    assert.equal(unscopedAsg.has('T-empty'), false)

    // Verify inspect.tickets() matches per-ticket ticket()
    const c = { db, now: () => 10_000, projects: [] }
    const batchViews = tickets(c, { includeArchived: true })
    const singleViews = batchViews.map((v) => ticket(c, v.id)!)
    assert.deepStrictEqual(batchViews, singleViews)
  } finally {
    db.close()
  }
})

test('legacy database backfill is idempotent on writable openStore and falls back cleanly on readOnly openStore', () => {
  const dir = tempDir('sa-ticket-summary-legacy-')
  const dbPath = join(dir, 'hub.db')

  // 1. Seed a legacy database without ticket_summary or its triggers
  const legacy = openStore(dbPath)
  try {
    legacy.exec(`
      DROP TRIGGER IF EXISTS ticket_summary_activity_after_insert;
      DROP TRIGGER IF EXISTS ticket_summary_assignment_after_insert;
      DROP TABLE IF EXISTS ticket_summary;
    `)
    tx(legacy, () => {
      insertTicket(legacy, 'T-1', 1_000, true)
      insertTicket(legacy, 'T-2', 1_001, false)
      insertTicket(legacy, 'T-3', 1_002, false)

      insertAssignmentWithDepth(legacy, {
        id: 'A-1-a',
        ticketId: 'T-1',
        role: 'work',
        prompt: 'first',
        context: [],
        attempt: 1,
        createdAt: 2_000,
        depth: 0,
      })
      insertAssignmentWithDepth(legacy, {
        id: 'A-1-b',
        ticketId: 'T-1',
        role: 'review',
        prompt: 'tie winner',
        context: [],
        attempt: 1,
        createdAt: 2_000,
        depth: 0,
      })
      insertAssignmentWithDepth(legacy, {
        id: 'A-1-old',
        ticketId: 'T-1',
        role: 'work',
        prompt: 'older out-of-order',
        context: [],
        attempt: 1,
        createdAt: 1_500,
        depth: 0,
      })
      insertActivity(legacy, {
        ticketId: 'T-1',
        assignmentId: 'A-1-a',
        kind: 'text',
        text: 'step 1',
        at: 3_000,
      })
      insertActivity(legacy, {
        ticketId: 'T-1',
        assignmentId: 'A-1-b',
        kind: 'tool',
        text: 'step 2',
        meta: { tool: 'read', output: 'stripped' },
        at: 3_100,
      })

      // T-2: activity only
      insertActivity(legacy, {
        ticketId: 'T-2',
        assignmentId: 'A-none',
        kind: 'text',
        text: 'only act',
        at: 3_200,
      })

      // T-3: assignment only
      insertAssignmentWithDepth(legacy, {
        id: 'A-3-a',
        ticketId: 'T-3',
        role: 'work',
        prompt: 'only asg',
        context: [],
        attempt: 1,
        createdAt: 2_500,
        depth: 0,
      })
    })
  } finally {
    legacy.close()
  }

  // 2. Open legacy DB read-only: must NOT create ticket_summary, and all summary + inspect queries must succeed via fallback
  const ro = openStore(dbPath, { readOnly: true })
  let roTicketsView: ReturnType<typeof tickets>
  let roActUnscoped: ReturnType<typeof listTicketActivitySummaries>
  let roAsgUnscoped: ReturnType<typeof listLatestAssignmentSummariesByTicket>
  try {
    const hasTable = ro
      .prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'ticket_summary'")
      .get()
    assert.equal(hasTable, undefined)

    roActUnscoped = listTicketActivitySummaries(ro, undefined)
    assert.equal(roActUnscoped.size, 2)
    assert.equal(roActUnscoped.get('T-1')?.count, 2)
    assert.deepStrictEqual(roActUnscoped.get('T-1')?.latest.meta, { tool: 'read' })
    assert.deepStrictEqual(listTicketActivitySummaries(ro, ['T-1', 'T-2', 'T-3']), roActUnscoped)
    assert.deepStrictEqual(
      listTicketActivitySummaries(ro, 'T-1').get('T-1'),
      roActUnscoped.get('T-1'),
    )

    roAsgUnscoped = listLatestAssignmentSummariesByTicket(ro, undefined)
    assert.equal(roAsgUnscoped.size, 2)
    assert.equal(roAsgUnscoped.get('T-1')?.id, 'A-1-b')
    assert.equal(roAsgUnscoped.get('T-3')?.id, 'A-3-a')
    assert.deepStrictEqual(
      listLatestAssignmentSummariesByTicket(ro, ['T-1', 'T-2', 'T-3']),
      roAsgUnscoped,
    )

    roTicketsView = tickets({ db: ro, now: () => 10_000, projects: [] }, { includeArchived: true })
    assert.equal(roTicketsView.length, 3)
  } finally {
    ro.close()
  }

  // 3. Open writable: triggers one-time backfill and installs triggers
  const upgraded = openStore(dbPath)
  try {
    const hasTable = upgraded
      .prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'ticket_summary'")
      .get()
    assert.ok(hasTable)

    assert.deepStrictEqual(listTicketActivitySummaries(upgraded, undefined), roActUnscoped)
    assert.deepStrictEqual(
      listLatestAssignmentSummariesByTicket(upgraded, undefined),
      roAsgUnscoped,
    )
    const upgradedTicketsView = tickets(
      { db: upgraded, now: () => 10_000, projects: [] },
      { includeArchived: true },
    )
    assert.deepStrictEqual(upgradedTicketsView, roTicketsView)

    // Subsequent inserts update ticket_summary via triggers
    insertActivity(upgraded, {
      ticketId: 'T-1',
      assignmentId: 'A-1-b',
      kind: 'text',
      text: 'step 3',
      at: 3_300,
    })
    assert.equal(listTicketActivitySummaries(upgraded, 'T-1').get('T-1')?.count, 3)
  } finally {
    upgraded.close()
  }

  // 4. Re-open writable a second time: idempotent, counts preserved
  const reopened = openStore(dbPath)
  try {
    assert.equal(listTicketActivitySummaries(reopened, 'T-1').get('T-1')?.count, 3)
    assert.equal(listLatestAssignmentSummariesByTicket(reopened, undefined).get('T-1')?.id, 'A-1-b')
  } finally {
    reopened.close()
  }
})

test('ticket_summary stays in sync across activity and assignment DELETE and key-column UPDATE statements', () => {
  const db = openStore(':memory:')
  try {
    const assertParity = (label: string) => {
      const refAct = referenceActivitySummaries(db)
      const matAct = listTicketActivitySummaries(db, undefined)
      assert.equal(matAct.size, refAct.size, `${label}: activity map size`)
      for (const [tid, expected] of refAct) {
        const actual = matAct.get(tid)
        assert.ok(actual, `${label}: missing activity summary for ${tid}`)
        assert.equal(actual.count, expected.count, `${label}: activity count for ${tid}`)
        assert.equal(actual.latest.id, expected.id, `${label}: latest activity id for ${tid}`)
        assert.equal(actual.latest.text, expected.text, `${label}: latest activity text for ${tid}`)
      }

      const refAsg = referenceLatestAssignments(db)
      const matAsg = listLatestAssignmentSummariesByTicket(db, undefined)
      assert.equal(matAsg.size, refAsg.size, `${label}: assignment map size`)
      for (const [tid, expected] of refAsg) {
        assert.deepStrictEqual(
          matAsg.get(tid),
          expected,
          `${label}: latest assignment mismatch for ${tid}`,
        )
      }
    }

    let act1Id = 0
    let act2Id = 0
    let act3Id = 0
    tx(db, () => {
      insertTicket(db, 'T-a', 1_000)
      insertTicket(db, 'T-b', 1_001)
      insertTicket(db, 'T-c', 1_002)

      insertAssignmentWithDepth(db, {
        id: 'A-1',
        ticketId: 'T-a',
        role: 'work',
        prompt: 'p1',
        context: [],
        attempt: 1,
        createdAt: 2_000,
        depth: 0,
      })
      insertAssignmentWithDepth(db, {
        id: 'A-2',
        ticketId: 'T-a',
        role: 'work',
        prompt: 'p2',
        context: [],
        attempt: 2,
        createdAt: 3_000,
        depth: 0,
      })
      insertAssignmentWithDepth(db, {
        id: 'A-3',
        ticketId: 'T-a',
        role: 'review',
        prompt: 'p3',
        context: [],
        attempt: 1,
        createdAt: 3_000,
        depth: 0,
      })

      act1Id = insertActivity(db, {
        ticketId: 'T-a',
        assignmentId: 'A-1',
        kind: 'text',
        text: 'step 1',
        at: 2_100,
      }).id
      act2Id = insertActivity(db, {
        ticketId: 'T-a',
        assignmentId: 'A-2',
        kind: 'text',
        text: 'step 2',
        at: 3_100,
      }).id
      act3Id = insertActivity(db, {
        ticketId: 'T-a',
        assignmentId: 'A-3',
        kind: 'text',
        text: 'step 3',
        at: 3_200,
      }).id
    })
    assertParity('initial seed')

    // 1. Delete non-latest activity -> count decrements, latest unchanged
    db.prepare('DELETE FROM activity WHERE id = ?').run(act1Id)
    assertParity('after deleting non-latest activity')

    // 2. Delete latest activity -> rolls back to previous activity
    db.prepare('DELETE FROM activity WHERE id = ?').run(act3Id)
    assertParity('after deleting latest activity')

    // 3. Move remaining activity to a brand-new ticket T-b via UPDATE ticket_id
    db.prepare('UPDATE activity SET ticket_id = ? WHERE id = ?').run('T-b', act2Id)
    assertParity('after moving activity ticket_id to T-b')

    // 4. Delete last activity on T-b (which has no assignments) -> cleans up empty ticket_summary row
    db.prepare('DELETE FROM activity WHERE id = ?').run(act2Id)
    assertParity('after deleting last activity on T-b')
    assert.equal(
      db.prepare('SELECT 1 FROM ticket_summary WHERE ticket_id = ?').get('T-b'),
      undefined,
      'empty ticket_summary row should be cleaned up when no activity or assignment remains',
    )

    // 5. Update assignment created_at so A-1 becomes newer than A-2/A-3
    db.prepare('UPDATE assignment SET created_at = ? WHERE id = ?').run(4_000, 'A-1')
    assertParity('after updating assignment created_at to newest')

    // 6. Delete latest assignment (A-1) -> rolls back to A-3 (equal timestamp tie-break over A-2)
    db.prepare('DELETE FROM assignment WHERE id = ?').run('A-1')
    assertParity('after deleting latest assignment A-1')

    // 7. Rename assignment id and reparent A-3 to T-c
    db.prepare('UPDATE assignment SET id = ?, ticket_id = ? WHERE id = ?').run(
      'A-3-moved',
      'T-c',
      'A-3',
    )
    assertParity('after renaming and reparenting assignment A-3 to T-c')

    // 8. Delete remaining assignments on T-a and T-c -> ticket_summary becomes empty
    db.prepare('DELETE FROM assignment WHERE id IN (?, ?)').run('A-2', 'A-3-moved')
    assertParity('after deleting all remaining assignments')
    assert.equal(
      (db.prepare('SELECT COUNT(*) AS c FROM ticket_summary').get() as { c: number }).c,
      0,
      'ticket_summary should have no leftover empty rows',
    )
  } finally {
    db.close()
  }
})

test('missing ticket_summary fallback does not swallow unrelated SQLite errors when ticket_summary exists', () => {
  const db = openStore(':memory:')
  try {
    // Drop a column referenced by the summary query while keeping ticket_summary present:
    // SQLite raises ERR_SQLITE_ERROR (errcode=1), but tableExists('ticket_summary') is true,
    // so the error must propagate instead of falling back.
    db.exec('DROP TABLE ticket_summary; CREATE TABLE ticket_summary (ticket_id TEXT PRIMARY KEY);')
    assert.throws(
      () => listTicketActivitySummaries(db, undefined),
      (err: unknown) =>
        err instanceof Error && (err as Error & { code?: unknown }).code === 'ERR_SQLITE_ERROR',
    )
    assert.throws(
      () => listLatestAssignmentSummariesByTicket(db, undefined),
      (err: unknown) =>
        err instanceof Error && (err as Error & { code?: unknown }).code === 'ERR_SQLITE_ERROR',
    )
  } finally {
    db.close()
  }
})

function referenceMaxJournalAt(db: Db): Map<string, number> {
  const rows = db
    .prepare(
      'SELECT ticket_id, MAX(at) AS at FROM journal WHERE ticket_id IS NOT NULL GROUP BY ticket_id',
    )
    .all() as { ticket_id: string; at: number | null }[]
  const map = new Map<string, number>()
  for (const r of rows) {
    if (typeof r.at === 'number') map.set(r.ticket_id, r.at)
  }
  return map
}

function referenceLatestStartedAssignees(
  db: Db,
): Map<string, { assigneeJson: string; kind: string }> {
  const rows = db
    .prepare(
      `SELECT j.ticket_id,
              json_extract(j.data, '$.assignee') AS assignee,
              x.role AS kind
         FROM (
           SELECT ticket_id, MAX(seq) AS max_seq
             FROM journal
            WHERE kind = 'assignment.started'
              AND ticket_id IS NOT NULL
              AND json_extract(data, '$.assignee') IS NOT NULL
            GROUP BY ticket_id
         ) latest
         JOIN journal j ON j.seq = latest.max_seq
         JOIN assignment x ON x.id = j.assignment_id`,
    )
    .all() as { ticket_id: string; assignee: string; kind: string }[]
  const map = new Map<string, { assigneeJson: string; kind: string }>()
  for (const r of rows) {
    map.set(r.ticket_id, { assigneeJson: r.assignee, kind: r.kind })
  }
  return map
}

test('upgrading an existing ticket_summary table without journal columns backfills accurately and falls back cleanly on readOnly openStore', () => {
  const dir = tempDir('sa-ticket-summary-journal-upgrade-')
  const dbPath = join(dir, 'hub.db')

  // 1. Seed a pre-upgrade DB that has the original 6-column ticket_summary table without journal columns/triggers
  const preUpgrade = openStore(dbPath)
  try {
    preUpgrade.exec(`
      DROP TRIGGER IF EXISTS ticket_summary_journal_after_insert;
      DROP TRIGGER IF EXISTS ticket_summary_journal_after_delete;
      DROP TRIGGER IF EXISTS ticket_summary_journal_after_update;
      DROP TRIGGER IF EXISTS ticket_summary_activity_after_delete;
      DROP TRIGGER IF EXISTS ticket_summary_activity_after_update;
      DROP TRIGGER IF EXISTS ticket_summary_assignment_after_delete;
      DROP TRIGGER IF EXISTS ticket_summary_assignment_after_update;
      DROP TABLE IF EXISTS ticket_summary;
      CREATE TABLE ticket_summary (
        ticket_id TEXT PRIMARY KEY,
        activity_count INTEGER NOT NULL DEFAULT 0,
        latest_activity_id INTEGER,
        latest_assignment_id TEXT,
        latest_assignment_created_at INTEGER,
        latest_assignment_rowid INTEGER
      );
    `)
    tx(preUpgrade, () => {
      insertTicket(preUpgrade, 'T-1', 1_000, false)
      insertTicket(preUpgrade, 'T-2', 1_001, false)
      insertTicket(preUpgrade, 'T-3', 1_002, true)
      insertAssignmentWithDepth(preUpgrade, {
        id: 'A-1',
        ticketId: 'T-1',
        role: 'work',
        prompt: 'p1',
        context: [],
        attempt: 1,
        createdAt: 2_000,
        depth: 0,
      })
      insertAssignmentWithDepth(preUpgrade, {
        id: 'A-1-rev',
        ticketId: 'T-1',
        role: 'review',
        prompt: 'p2',
        context: [],
        attempt: 1,
        createdAt: 2_500,
        depth: 0,
      })
      preUpgrade
        .prepare(
          'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
        )
        .run(
          2_100,
          'assignment.started',
          'T-1',
          'A-1',
          JSON.stringify({ assignee: { profile: 'p-work', agent: 'claude-code' } }),
        )
      preUpgrade
        .prepare(
          'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
        )
        .run(
          2_600,
          'assignment.started',
          'T-1',
          'A-1-rev',
          JSON.stringify({ assignee: { profile: 'p-rev', agent: 'codex' } }),
        )
      // Out-of-order timestamp and non-assignee journal entries
      preUpgrade
        .prepare(
          'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
        )
        .run(4_000, 'assignment.ended', 'T-1', 'A-1-rev', JSON.stringify({ durationMs: 500 }))
      preUpgrade
        .prepare(
          'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
        )
        .run(3_000, 'ticket.note', 'T-2', null, JSON.stringify({ msg: 'hi' }))
      // Global journal entry with NULL ticket_id must be ignored
      preUpgrade
        .prepare(
          'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
        )
        .run(9_999, 'hub.started', null, null, JSON.stringify({}))
    })
  } finally {
    preUpgrade.close()
  }

  // 2. Read-only open on pre-upgrade DB: must not mutate schema and must fall back cleanly
  const ro = openStore(dbPath, { readOnly: true })
  let roViews: ReturnType<typeof tickets>
  let roMaxJournal: Map<string, number>
  let roStarted: Map<string, { assigneeJson: string; kind: string }>
  try {
    const cols = ro.prepare('PRAGMA table_info(ticket_summary)').all() as { name: string }[]
    assert.equal(
      cols.some((c) => c.name === 'max_journal_at'),
      false,
    )
    assert.equal(
      cols.some((c) => c.name === 'latest_started_journal_seq'),
      false,
    )

    roMaxJournal = maxJournalAtByTicket(ro)
    assert.deepStrictEqual(roMaxJournal, referenceMaxJournalAt(ro))
    assert.deepStrictEqual(maxJournalAtByTicket(ro, ['T-1', 'T-2', 'T-3']), roMaxJournal)

    roStarted = listLatestStartedAssigneesByTicket(ro)
    assert.deepStrictEqual(roStarted, referenceLatestStartedAssignees(ro))
    assert.deepStrictEqual(listLatestStartedAssigneesByTicket(ro, ['T-1', 'T-2']), roStarted)

    const boardFallback = listTicketBoardRowsByLifecycle(ro, 'all')
    assert.equal(boardFallback.boardSummary, undefined)
    assert.equal(boardFallback.rows.length, 3)

    roViews = tickets({ db: ro, now: () => 10_000, projects: [] }, { includeArchived: true })
    assert.equal(roViews.length, 3)
  } finally {
    ro.close()
  }

  // 3. Writable open: adds columns, backfills in one transaction, upgrades triggers
  const upgraded = openStore(dbPath)
  try {
    const cols = upgraded.prepare('PRAGMA table_info(ticket_summary)').all() as { name: string }[]
    assert.ok(cols.some((c) => c.name === 'max_journal_at'))
    assert.ok(cols.some((c) => c.name === 'latest_started_journal_seq'))

    assert.deepStrictEqual(maxJournalAtByTicket(upgraded), roMaxJournal)
    assert.deepStrictEqual(listLatestStartedAssigneesByTicket(upgraded), roStarted)

    const boardLoaded = listTicketBoardRowsByLifecycle(upgraded, 'all')
    assert.ok(boardLoaded.boardSummary)
    assert.deepStrictEqual(boardLoaded.boardSummary.maxJournalAt, roMaxJournal)
    assert.deepStrictEqual(boardLoaded.boardSummary.latestStartedAssignees, roStarted)

    const upgradedViews = tickets(
      { db: upgraded, now: () => 10_000, projects: [] },
      { includeArchived: true },
    )
    assert.deepStrictEqual(upgradedViews, roViews)

    // Verify upgraded activity/assignment delete triggers preserve rows with journal summaries
    upgraded.prepare('DELETE FROM assignment WHERE ticket_id = ?').run('T-1')
    assert.equal(maxJournalAtByTicket(upgraded).get('T-1'), 4_000)
  } finally {
    upgraded.close()
  }

  // 4. Re-opening writable is idempotent
  const reopened = openStore(dbPath)
  try {
    assert.equal(maxJournalAtByTicket(reopened).get('T-1'), 4_000)
    assert.equal(maxJournalAtByTicket(reopened).get('T-2'), 3_000)
  } finally {
    reopened.close()
  }
})

test('ticket_summary stays in sync across journal INSERT, UPDATE, and DELETE and preserves rows with journal data when activity/assignment are deleted', () => {
  const db = openStore(':memory:')
  try {
    const assertJournalParity = (label: string) => {
      assert.deepStrictEqual(
        maxJournalAtByTicket(db),
        referenceMaxJournalAt(db),
        `${label}: maxJournalAtByTicket mismatch`,
      )
      assert.deepStrictEqual(
        listLatestStartedAssigneesByTicket(db),
        referenceLatestStartedAssignees(db),
        `${label}: listLatestStartedAssigneesByTicket mismatch`,
      )
    }

    let j1 = 0
    let j2 = 0
    let j3 = 0
    let j4 = 0
    tx(db, () => {
      insertTicket(db, 'TJ-1', 1_000)
      insertTicket(db, 'TJ-2', 1_001)
      insertAssignmentWithDepth(db, {
        id: 'AJ-1',
        ticketId: 'TJ-1',
        role: 'work',
        prompt: 'p1',
        context: [],
        attempt: 1,
        createdAt: 2_000,
        depth: 0,
      })
      insertAssignmentWithDepth(db, {
        id: 'AJ-2',
        ticketId: 'TJ-1',
        role: 'review',
        prompt: 'p2',
        context: [],
        attempt: 1,
        createdAt: 2_500,
        depth: 0,
      })
      insertAssignmentWithDepth(db, {
        id: 'AJ-3',
        ticketId: 'TJ-2',
        role: 'work',
        prompt: 'p3',
        context: [],
        attempt: 1,
        createdAt: 2_600,
        depth: 0,
      })

      j1 = Number(
        db
          .prepare(
            'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
          )
          .run(
            3_000,
            'assignment.started',
            'TJ-1',
            'AJ-1',
            JSON.stringify({ assignee: { profile: 'p1', agent: 'claude-code' } }),
          ).lastInsertRowid,
      )
      // Out-of-order earlier timestamp must not lower max_journal_at
      j2 = Number(
        db
          .prepare(
            'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
          )
          .run(
            2_900,
            'assignment.started',
            'TJ-1',
            'AJ-2',
            JSON.stringify({ assignee: { profile: 'p2', agent: 'codex' } }),
          ).lastInsertRowid,
      )
      // assignment.started without $.assignee must not overwrite latest_started_journal_seq
      j3 = Number(
        db
          .prepare(
            'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
          )
          .run(3_500, 'assignment.started', 'TJ-1', 'AJ-2', JSON.stringify({ note: 'no assignee' }))
          .lastInsertRowid,
      )
      // NULL ticket_id row must be ignored
      j4 = Number(
        db
          .prepare(
            'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
          )
          .run(9_000, 'hub.tick', null, null, JSON.stringify({})).lastInsertRowid,
      )
    })
    assertJournalParity('initial inserts')

    // 1. Delete latest started journal row (j2) -> rolls back to j1
    db.prepare('DELETE FROM journal WHERE seq = ?').run(j2)
    assertJournalParity('after deleting j2')

    // 2. Update j3 timestamp and add assignee -> updates both max_journal_at and latest_started_journal_seq
    db.prepare('UPDATE journal SET at = ?, data = ? WHERE seq = ?').run(
      4_200,
      JSON.stringify({ assignee: { profile: 'p3', agent: 'pi' } }),
      j3,
    )
    assertJournalParity('after updating j3 at and data')

    // 3. Reparent j3 to TJ-2 and point assignment_id to AJ-3
    db.prepare('UPDATE journal SET ticket_id = ?, assignment_id = ? WHERE seq = ?').run(
      'TJ-2',
      'AJ-3',
      j3,
    )
    assertJournalParity('after reparenting j3 to TJ-2')

    // 4. Attach previously NULL-ticket row j4 to TJ-2
    db.prepare('UPDATE journal SET ticket_id = ? WHERE seq = ?').run('TJ-2', j4)
    assertJournalParity('after attaching j4 to TJ-2')

    // 5. Detach j4 back to NULL ticket_id
    db.prepare('UPDATE journal SET ticket_id = NULL WHERE seq = ?').run(j4)
    assertJournalParity('after detaching j4 to NULL')

    // 6. Deleting all activities and assignments on TJ-1 must NOT delete its ticket_summary row while j1 exists
    db.prepare('DELETE FROM activity WHERE ticket_id = ?').run('TJ-1')
    db.prepare('DELETE FROM assignment WHERE ticket_id = ?').run('TJ-1')
    assert.equal(maxJournalAtByTicket(db).get('TJ-1'), 3_000)

    // 7. Deleting j1 (last journal row on TJ-1 with no activity/assignment) cleans up TJ-1's ticket_summary row
    db.prepare('DELETE FROM journal WHERE seq = ?').run(j1)
    assertJournalParity('after deleting last journal row on TJ-1')
    assert.equal(
      db.prepare('SELECT 1 FROM ticket_summary WHERE ticket_id = ?').get('TJ-1'),
      undefined,
      'empty ticket_summary row should be cleaned up once activity, assignment, and journal are all empty',
    )
  } finally {
    db.close()
  }
})
