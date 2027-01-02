import { test } from 'node:test'
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { performance } from 'node:perf_hooks'
import { DatabaseSync } from 'node:sqlite'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import { getLastLaunchedProfile } from '../../src/hub/repos/assignments.ts'
import { getLatestCumulativeSessionCostUsd } from '../../src/hub/repos/journal.ts'
import { tempDir } from '../support/tmp.ts'

const REQUIRED_INDEXES = [
  'assignment_ticket_created',
  'assignment_ticket_latest',
  'assignment_ticket_status',
  'assignment_status_created',
  'assignment_session_ref',
  'report_assignment',
  'report_ticket',
  'report_status_at',
  'input_ticket',
  'input_trigger',
  'decision_trigger',
  'decision_ticket',
  'trigger_thread_received',
  'trigger_disposition',
  'outbox_due',
  'outbox_ticket_sent',
  'subscription_thread',
  'journal_ticket_at',
  'journal_kind',
  'journal_plan',
  'journal_assignment_started_assignee',
  'conversation_by_to',
  'conversation_by_speaker_ticket',
  'conversation_by_trigger_speaker',
  'ticket_created_id',
  'ticket_live',
  'ticket_unarchived_created_id',
  'hook_run_created_id',
  'hook_run_plan_created_id',
  'hook_run_hook_created_id',
  'hook_run_project_created_id',
  'hook_run_status_created_id',
] as const

interface HotPathQuery {
  name: string
  table: string
  requiredIndex: (typeof REQUIRED_INDEXES)[number]
  sql: string
  params: (string | number)[]
}

const HOT_PATH_QUERIES: readonly HotPathQuery[] = [
  {
    name: 'assignment: latest summary by ticket_id',
    table: 'assignment',
    requiredIndex: 'assignment_ticket_created',
    sql: 'SELECT id, status, role, ended_reason, failure, created_at FROM assignment WHERE ticket_id = ? ORDER BY created_at DESC, rowid DESC LIMIT 1',
    params: ['T-10'],
  },
  {
    name: 'assignment: session map scoped by ticket_id',
    table: 'assignment',
    requiredIndex: 'assignment_ticket_created',
    sql: 'SELECT id, session_ref FROM assignment WHERE ticket_id = ?',
    params: ['T-10'],
  },
  {
    name: 'assignment: check active status for ticket',
    table: 'assignment',
    requiredIndex: 'assignment_ticket_status',
    sql: 'SELECT 1 FROM assignment WHERE ticket_id = ? AND status = ? LIMIT 1',
    params: ['T-10', 'running'],
  },
  {
    name: 'assignment: list running assignments by status',
    table: 'assignment',
    requiredIndex: 'assignment_status_created',
    sql: "SELECT id, ticket_id, role, prompt, context, session_ref, accepted, created_at FROM assignment WHERE status = 'running'",
    params: [],
  },
  {
    name: 'report: latest report by assignment_id',
    table: 'report',
    requiredIndex: 'report_assignment',
    sql: 'SELECT status, data FROM report WHERE assignment_id = ? ORDER BY id DESC LIMIT 1',
    params: ['A-10-1'],
  },
  {
    name: 'report: latest non-progress report by ticket_id',
    table: 'report',
    requiredIndex: 'report_ticket',
    sql: "SELECT id, assignment_id, status, data, at FROM report WHERE ticket_id = ? AND status != 'progress' ORDER BY id DESC LIMIT 1",
    params: ['T-10'],
  },
  {
    name: 'report: global deliverable reports ordered by recency',
    table: 'report',
    requiredIndex: 'report_status_at',
    sql: "SELECT r.id FROM report r WHERE r.status = 'ready' ORDER BY r.at DESC, r.id DESC",
    params: [],
  },
  {
    name: 'input: first input summary by ticket_id',
    table: 'input',
    requiredIndex: 'input_ticket',
    sql: "SELECT json_extract(item, '$.title') AS title, json_extract(item, '$.text') AS text FROM input WHERE ticket_id = ? ORDER BY id LIMIT 1",
    params: ['T-10'],
  },
  {
    name: 'input: ticket lookup by trigger_id',
    table: 'input',
    requiredIndex: 'input_trigger',
    sql: 'SELECT ticket_id FROM input WHERE trigger_id = ? LIMIT 1',
    params: ['TR-10-1'],
  },
  {
    name: 'decision: latest decision by trigger_id',
    table: 'decision',
    requiredIndex: 'decision_trigger',
    sql: 'SELECT trigger_id, ticket_id FROM decision WHERE trigger_id = ? ORDER BY id DESC LIMIT 1',
    params: ['TR-10-1'],
  },
  {
    name: 'decision: latest decision by ticket_id',
    table: 'decision',
    requiredIndex: 'decision_ticket',
    sql: 'SELECT trigger_id, ticket_id FROM decision WHERE ticket_id = ? ORDER BY id DESC LIMIT 1',
    params: ['T-10'],
  },
  {
    name: 'trigger: queued handback check by disposition',
    table: 'trigger',
    requiredIndex: 'trigger_disposition',
    sql: "SELECT 1 FROM trigger WHERE disposition = 'queued' AND json_extract(data, '$.meta.handbackFrom') = ? LIMIT 1",
    params: ['T-10'],
  },
  {
    name: 'trigger: recent triggers by thread_id',
    table: 'trigger',
    requiredIndex: 'trigger_thread_received',
    sql: 'SELECT data FROM trigger WHERE thread_id = ? ORDER BY received_at DESC LIMIT ?',
    params: ['gui:thread-1', 10],
  },
  {
    name: 'outbox: poll due unsent rows',
    table: 'outbox',
    requiredIndex: 'outbox_due',
    sql: 'SELECT id, ticket_id, address, body, attempts FROM outbox WHERE sent = 0 AND next_at <= ? ORDER BY id',
    params: [1_700_009_999_999],
  },
  {
    name: 'outbox: sent messages by ticket_id',
    table: 'outbox',
    requiredIndex: 'outbox_ticket_sent',
    sql: 'SELECT id, body, next_at AS at FROM outbox WHERE ticket_id = ? AND sent = 1 ORDER BY id DESC LIMIT ?',
    params: ['T-10', 20],
  },
  {
    name: 'subscription: live subscribed tickets by thread_id',
    table: 'subscription',
    requiredIndex: 'subscription_thread',
    sql: 'SELECT s.ticket_id FROM subscription s JOIN ticket t ON t.id = s.ticket_id WHERE s.thread_id = ? AND t.ended IS NULL AND t.archived IS NULL',
    params: ['gui:thread-1'],
  },
  {
    name: 'journal: ended assignments by kind',
    table: 'journal',
    requiredIndex: 'journal_kind',
    sql: "SELECT ticket_id, assignment_id, data FROM journal WHERE kind = 'assignment.ended' ORDER BY seq",
    params: [],
  },
  {
    name: 'journal: plan timeline by json planId',
    table: 'journal',
    requiredIndex: 'journal_plan',
    sql: "SELECT seq, at, kind, ticket_id, data FROM journal WHERE json_extract(data, '$.planId') = ? ORDER BY seq DESC LIMIT ?",
    params: [1, 100],
  },
  {
    name: 'conversation: scoped page by target_to',
    table: 'conversation',
    requiredIndex: 'conversation_by_to',
    sql: 'SELECT id, body, at FROM conversation WHERE target_to = ? ORDER BY id DESC LIMIT ?',
    params: ['T-10', 50],
  },
  {
    name: 'conversation: main scope page by target_to',
    table: 'conversation',
    requiredIndex: 'conversation_by_to',
    sql: "SELECT id, body, at FROM conversation WHERE target_to = 'main' ORDER BY id DESC LIMIT ?",
    params: [50],
  },
  {
    name: 'conversation: scoped long-poll after id by target_to',
    table: 'conversation',
    requiredIndex: 'conversation_by_to',
    sql: 'SELECT id, body, at FROM conversation WHERE id > ? AND target_to = ? ORDER BY id ASC LIMIT ?',
    params: [5, 'main', 50],
  },
  {
    name: 'conversation: person messages by speaker and ticket_id',
    table: 'conversation',
    requiredIndex: 'conversation_by_speaker_ticket',
    sql: "SELECT id, body, at FROM conversation WHERE speaker = 'person' AND ticket_id = ? ORDER BY id DESC LIMIT ?",
    params: ['T-10', 50],
  },
  {
    name: 'conversation: router lookup by trigger_id and speaker',
    table: 'conversation',
    requiredIndex: 'conversation_by_trigger_speaker',
    sql: "SELECT 1 FROM conversation WHERE trigger_id = ? AND speaker = 'router' LIMIT 1",
    params: ['TR-10-1'],
  },
  {
    name: 'hook_run: list runs by plan_id ordered by recency',
    table: 'hook_run',
    requiredIndex: 'hook_run_plan_created_id',
    sql: 'SELECT id, status, created_at FROM hook_run WHERE plan_id = ? ORDER BY created_at DESC, id DESC LIMIT ?',
    params: [1, 50],
  },
  {
    name: 'hook_run: list runs by hook_id ordered by recency',
    table: 'hook_run',
    requiredIndex: 'hook_run_hook_created_id',
    sql: 'SELECT id, status, created_at FROM hook_run WHERE hook_id = ? ORDER BY created_at DESC, id DESC LIMIT ?',
    params: ['hook-1', 50],
  },
  {
    name: 'hook_run: list runs by project_id ordered by recency',
    table: 'hook_run',
    requiredIndex: 'hook_run_project_created_id',
    sql: 'SELECT id, status, created_at FROM hook_run WHERE project_id = ? ORDER BY created_at DESC, id DESC LIMIT ?',
    params: ['prj-1', 50],
  },
  {
    name: 'hook_run: list runs by status ordered by recency',
    table: 'hook_run',
    requiredIndex: 'hook_run_status_created_id',
    sql: 'SELECT id, status, created_at FROM hook_run WHERE status = ? ORDER BY created_at DESC, id DESC LIMIT ?',
    params: ['failed', 50],
  },
]

function seedSampleData(db: Db): void {
  const baseAt = 1_700_000_000_000
  db.exec('BEGIN')
  const insTicket = db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  )
  const insSub = db.prepare('INSERT INTO subscription (ticket_id, thread_id) VALUES (?, ?)')
  const insTrig = db.prepare(
    'INSERT INTO trigger (id, thread_id, data, disposition, reason, received_at) VALUES (?, ?, ?, ?, ?, ?)',
  )
  const insDec = db.prepare(
    'INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, note, ticket_id, policy_version, candidate, at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  )
  const insAssign = db.prepare(
    'INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, failure, ended_reason, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  )
  const insReport = db.prepare(
    'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
  )
  const insInput = db.prepare(
    'INSERT INTO input (ticket_id, trigger_id, item, assignment_id) VALUES (?, ?, ?, ?)',
  )
  const insJournal = db.prepare(
    'INSERT INTO journal (at, kind, trigger_id, ticket_id, assignment_id, ref, data) VALUES (?, ?, ?, ?, ?, ?, ?)',
  )
  const insOutbox = db.prepare(
    'INSERT INTO outbox (ticket_id, address, body, attempts, next_at, sent, last_error) VALUES (?, ?, ?, ?, ?, ?, ?)',
  )
  const insConv = db.prepare('INSERT INTO conversation (body, at) VALUES (?, ?)')
  const insHookRun = db.prepare(
    `INSERT INTO hook_run (
       id, hook_id, hook_name, source_scope, event, entity_type, entity_id,
       plan_id, project_id, command, cwd, timeout_ms, visibility, status,
       triggered_by, created_at
     ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  )

  for (let i = 1; i <= 25; i++) {
    const tid = `T-${i}`
    const thread = `gui:thread-${i % 5}`
    const trId = `TR-${i}-1`
    const aId = `A-${i}-1`
    insTicket.run(
      tid,
      `ticket-${i}`,
      JSON.stringify({ triggerId: trId }),
      'gui',
      '[]',
      null,
      null,
      'working',
      null,
      baseAt + i,
    )
    insSub.run(tid, thread)
    insTrig.run(
      trId,
      thread,
      JSON.stringify({ id: trId, meta: { handbackFrom: tid } }),
      i === 25 ? 'queued' : 'routed',
      null,
      baseAt + i,
    )
    insDec.run(
      trId,
      thread,
      'explicit',
      'main_session',
      'accept',
      'ok',
      tid,
      'v1',
      '{}',
      baseAt + i,
    )
    insAssign.run(
      aId,
      tid,
      i === 25 ? 'running' : 'ended',
      'work',
      'work',
      '[]',
      null,
      1,
      1,
      null,
      null,
      baseAt + i,
    )
    insReport.run(tid, aId, 'ready', JSON.stringify({ summary: 'done' }), baseAt + i, 'worker')
    insInput.run(tid, trId, JSON.stringify({ title: tid, text: 'hello' }), aId)
    insJournal.run(
      baseAt + i,
      'assignment.ended',
      trId,
      tid,
      aId,
      null,
      JSON.stringify({ planId: i % 3 === 0 ? 1 : 2 }),
    )
    insOutbox.run(
      tid,
      'gui:main',
      JSON.stringify({ text: 'ok' }),
      0,
      baseAt + i,
      i === 25 ? 0 : 1,
      null,
    )
    insConv.run(
      JSON.stringify({
        speaker: 'router',
        to: i % 2 === 0 ? 'main' : tid,
        triggerId: trId,
        text: 'hi',
      }),
      baseAt + i,
    )
    insHookRun.run(
      `HR-${i}`,
      `hook-${(i % 3) + 1}`,
      `Hook ${(i % 3) + 1}`,
      'project',
      'plan.completed',
      'plan',
      `plan-${(i % 3) + 1}`,
      null,
      `prj-${(i % 3) + 1}`,
      'echo ok',
      '/tmp',
      5_000,
      'summary',
      i % 5 === 0 ? 'failed' : 'succeeded',
      'alice',
      baseAt + i,
    )
  }
  db.exec('COMMIT')
}

function explainDetails(db: Db, sql: string, params: (string | number)[]): string[] {
  const rows = db.prepare(`EXPLAIN QUERY PLAN ${sql}`).all(...params) as { detail: string }[]
  return rows.map((r) => r.detail)
}

function hasUnindexedFullScan(details: string[]): boolean {
  return details.some((d) => /^SCAN /.test(d) && !d.includes('USING COVERING INDEX'))
}

test('all hot-path queries use secondary or expression indexes without unindexed full table scans', () => {
  const db = openStore(':memory:')
  try {
    seedSampleData(db)

    const existingIndexes = new Set(
      (
        db.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
          name: string
        }[]
      ).map((r) => r.name),
    )
    for (const idx of REQUIRED_INDEXES) {
      assert.ok(existingIndexes.has(idx), `expected index ${idx} to exist after openStore`)
    }
    assert.equal(
      existingIndexes.has('conversation_to'),
      false,
      'superseded expression index conversation_to must be absent',
    )
    assert.equal(
      existingIndexes.has('conversation_trigger'),
      false,
      'superseded expression index conversation_trigger must be absent',
    )
    for (const legacy of ['hook_run_plan', 'hook_run_hook', 'hook_run_created']) {
      assert.equal(
        existingIndexes.has(legacy),
        false,
        `superseded legacy index ${legacy} must be absent`,
      )
    }

    for (const q of HOT_PATH_QUERIES) {
      const details = explainDetails(db, q.sql, q.params)
      assert.equal(
        hasUnindexedFullScan(details),
        false,
        `expected indexed plan for "${q.name}", got: ${details.join(' | ')}`,
      )
      assert.ok(
        details.some((d) => d.includes(q.requiredIndex)),
        `expected "${q.name}" to use index ${q.requiredIndex}, got: ${details.join(' | ')}`,
      )
    }
  } finally {
    db.close()
  }
})

test('removing any required index causes the query-plan check to detect an unindexed SCAN', () => {
  const checkedIndexes = new Set<string>()
  for (const q of HOT_PATH_QUERIES) {
    if (checkedIndexes.has(q.requiredIndex)) continue
    checkedIndexes.add(q.requiredIndex)

    const db = openStore(':memory:')
    try {
      seedSampleData(db)
      db.exec(`DROP INDEX ${q.requiredIndex}`)
      // For tables with multiple secondary indexes on the same leading column or fallback index,
      // dropping q.requiredIndex should either trigger an unindexed SCAN or stop using q.requiredIndex.
      const details = explainDetails(db, q.sql, q.params)
      assert.equal(
        details.some((d) => d.includes(q.requiredIndex)),
        false,
        `dropped index ${q.requiredIndex} should not appear in plan`,
      )
      // Verify that dropping all secondary indexes on the table reverts the query to an unindexed SCAN.
      const tableIndexes = (
        db
          .prepare(
            "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = ? AND sql IS NOT NULL",
          )
          .all(q.table) as { name: string }[]
      ).map((r) => r.name)
      for (const idx of tableIndexes) {
        db.exec(`DROP INDEX ${idx}`)
      }
      const unindexedDetails = explainDetails(db, q.sql, q.params)
      assert.equal(
        hasUnindexedFullScan(unindexedDetails),
        true,
        `expected "${q.name}" to revert to unindexed SCAN without indexes, got: ${unindexedDetails.join(' | ')}`,
      )
    } finally {
      db.close()
    }
  }
})

test('openStore idempotently creates missing secondary indexes on pre-existing databases without data loss', () => {
  const dir = tempDir('sa-store-idx-upgrade-')
  const dbPath = join(dir, 'hub.db')

  // Create a database with the full schema, seed data, then drop all new indexes to simulate a legacy DB file.
  const initial = openStore(dbPath)
  seedSampleData(initial)
  for (const idx of REQUIRED_INDEXES) {
    initial.exec(`DROP INDEX IF EXISTS ${idx}`)
  }
  const legacyCount = (
    initial.prepare('SELECT COUNT(*) AS n FROM assignment').get() as { n: number }
  ).n
  assert.equal(legacyCount, 25)
  initial.close()

  // Verify read-only openStore does not write DDL or fail on a legacy DB missing the indexes.
  const ro = openStore(dbPath, { readOnly: true })
  try {
    const roIndexes = new Set(
      (
        ro.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
          name: string
        }[]
      ).map((r) => r.name),
    )
    for (const idx of REQUIRED_INDEXES) {
      assert.equal(roIndexes.has(idx), false, `readOnly openStore must not create index ${idx}`)
    }
  } finally {
    ro.close()
  }

  // Re-open writable: all missing indexes should be created cleanly with zero data loss.
  const upgraded = openStore(dbPath)
  try {
    const upgradedIndexes = new Set(
      (
        upgraded.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
          name: string
        }[]
      ).map((r) => r.name),
    )
    for (const idx of REQUIRED_INDEXES) {
      assert.ok(upgradedIndexes.has(idx), `expected upgraded DB to have index ${idx}`)
    }
    assert.equal(
      (upgraded.prepare('SELECT COUNT(*) AS n FROM assignment').get() as { n: number }).n,
      25,
    )
    assert.equal(
      (upgraded.prepare('SELECT COUNT(*) AS n FROM conversation').get() as { n: number }).n,
      25,
    )
    assert.equal(
      (upgraded.prepare('SELECT COUNT(*) AS n FROM journal').get() as { n: number }).n,
      25,
    )
    assert.equal(
      (upgraded.prepare('SELECT COUNT(*) AS n FROM hook_run').get() as { n: number }).n,
      25,
    )
  } finally {
    upgraded.close()
  }

  // Re-open a second time to verify idempotency.
  const reopened = openStore(dbPath)
  try {
    assert.equal(
      (reopened.prepare('SELECT COUNT(*) AS n FROM ticket').get() as { n: number }).n,
      25,
    )
  } finally {
    reopened.close()
  }

  // Also ensure a raw sqlite connection sees the persisted indexes.
  const raw = new DatabaseSync(dbPath, { readOnly: true })
  try {
    const persisted = new Set(
      (
        raw.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
          name: string
        }[]
      ).map((r) => r.name),
    )
    for (const idx of REQUIRED_INDEXES) {
      assert.ok(persisted.has(idx), `expected persisted index ${idx}`)
    }
  } finally {
    raw.close()
  }
})

test('live ticket queries use partial index ticket_live without temp B-tree and filtered first-input lookup uses input_ticket', () => {
  const db = openStore(':memory:')
  try {
    seedSampleData(db)

    const liveTicketQueries = [
      {
        name: 'listLiveTicketPhaseRows',
        sql: "SELECT id, short_name, placement, ended, archived, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE ended IS NULL AND archived IS NULL ORDER BY created_at, id",
      },
      {
        name: 'listLiveTicketSummaries',
        sql: "SELECT id, short_name, placement, ended, archived, plan_id, created_at, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE ended IS NULL AND archived IS NULL ORDER BY created_at DESC, id DESC",
      },
    ]

    for (const q of liveTicketQueries) {
      const details = explainDetails(db, q.sql, [])
      assert.ok(
        details.some((d) => d.includes('SCAN ticket USING INDEX ticket_live')),
        `expected "${q.name}" to use partial index ticket_live, got: ${details.join(' | ')}`,
      )
      assert.equal(
        details.some((d) => d.includes('USE TEMP B-TREE FOR ORDER BY')),
        false,
        `expected "${q.name}" to avoid USE TEMP B-TREE FOR ORDER BY, got: ${details.join(' | ')}`,
      )
    }

    const unarchivedDetails = explainDetails(
      db,
      'SELECT id, short_name, mandate, ended, archived, placement, created_at FROM ticket WHERE archived IS NULL ORDER BY created_at, id',
      [],
    )
    assert.ok(
      unarchivedDetails.some((d) =>
        d.includes('SCAN ticket USING INDEX ticket_unarchived_created_id'),
      ),
      `expected "listTicketInspectRowsByLifecycle(non_archived)" to use partial index ticket_unarchived_created_id, got: ${unarchivedDetails.join(' | ')}`,
    )
    assert.equal(
      unarchivedDetails.some((d) => d.includes('USE TEMP B-TREE FOR ORDER BY')),
      false,
      `expected "listTicketInspectRowsByLifecycle(non_archived)" to avoid USE TEMP B-TREE FOR ORDER BY, got: ${unarchivedDetails.join(' | ')}`,
    )

    const firstInputDetails = explainDetails(
      db,
      `SELECT i.ticket_id,
              json_extract(i.item, '$.title') AS title,
              json_extract(i.item, '$.text') AS text
         FROM input i
         JOIN (
           SELECT ticket_id, MIN(id) AS min_id
             FROM input
            WHERE ticket_id IN (?, ?)
            GROUP BY ticket_id
         ) first_in ON first_in.min_id = i.id`,
      ['T-1', 'T-2'],
    )
    assert.ok(
      firstInputDetails.some((d) =>
        d.includes('SEARCH input USING COVERING INDEX input_ticket (ticket_id=?)'),
      ),
      `expected filtered listFirstTicketInputSummaries to use input_ticket covering index, got: ${firstInputDetails.join(' | ')}`,
    )

    // Dropping ticket_live should stop using ticket_live; dropping ticket_created_id as well
    // should revert both live-ticket queries to an unindexed SCAN + temp B-tree sort.
    db.exec('DROP INDEX ticket_live')
    for (const q of liveTicketQueries) {
      const afterDropLive = explainDetails(db, q.sql, [])
      assert.equal(
        afterDropLive.some((d) => d.includes('ticket_live')),
        false,
        `dropped index ticket_live should not appear in "${q.name}" plan`,
      )
    }
    db.exec('DROP INDEX ticket_unarchived_created_id')
    db.exec('DROP INDEX ticket_created_id')
    for (const q of liveTicketQueries) {
      const unindexedDetails = explainDetails(db, q.sql, [])
      assert.ok(
        unindexedDetails.some((d) => d.includes('USE TEMP B-TREE FOR ORDER BY')),
        `expected "${q.name}" without ticket_live, ticket_unarchived_created_id, or ticket_created_id to require temp B-tree sort, got: ${unindexedDetails.join(' | ')}`,
      )
    }
  } finally {
    db.close()
  }
})

test('ticket list preload queries use targeted indexes without temp B-trees and fail if any new index is dropped', () => {
  const queries: {
    name: string
    requiredIndex: string
    requireCovering?: boolean
    requireTempBTreeWhenDropped?: boolean
    sql: string
    params: (string | number)[]
  }[] = [
    {
      name: "listTicketInspectRowsByLifecycle('all')",
      requiredIndex: 'ticket_created_id',
      requireTempBTreeWhenDropped: true,
      sql: "SELECT id, short_name, placement, follows, ended, archived, plan_id, plan_step_id, created_at, json_extract(mandate, '$.longLived') AS long_lived FROM ticket ORDER BY created_at, id",
      params: [],
    },
    {
      name: 'listLatestAssignmentSummariesByTicket (unscoped)',
      requiredIndex: 'assignment_ticket_latest',
      requireTempBTreeWhenDropped: true,
      sql: `SELECT id, ticket_id, status, role, ended_reason, failure, created_at
              FROM (
                SELECT id, ticket_id, status, role, ended_reason, failure, created_at,
                       ROW_NUMBER() OVER (PARTITION BY ticket_id ORDER BY created_at DESC, rowid DESC) AS rn
                  FROM assignment
              )
             WHERE rn = 1`,
      params: [],
    },
    {
      name: 'listLatestAssignmentSummariesByTicket (scoped)',
      requiredIndex: 'assignment_ticket_latest',
      requireTempBTreeWhenDropped: true,
      sql: `SELECT id, ticket_id, status, role, ended_reason, failure, created_at
              FROM (
                SELECT id, ticket_id, status, role, ended_reason, failure, created_at,
                       ROW_NUMBER() OVER (PARTITION BY ticket_id ORDER BY created_at DESC, rowid DESC) AS rn
                  FROM assignment
                 WHERE ticket_id IN (?, ?)
              )
             WHERE rn = 1`,
      params: ['T-1', 'T-2'],
    },
    {
      name: 'maxJournalAtByTicket (unscoped)',
      requiredIndex: 'journal_ticket_at',
      requireCovering: true,
      sql: 'SELECT ticket_id, MAX(at) AS at FROM journal WHERE ticket_id IS NOT NULL GROUP BY ticket_id',
      params: [],
    },
    {
      name: 'maxJournalAtByTicket (scoped)',
      requiredIndex: 'journal_ticket_at',
      requireCovering: true,
      sql: 'SELECT ticket_id, MAX(at) AS at FROM journal WHERE ticket_id IN (?, ?) GROUP BY ticket_id',
      params: ['T-1', 'T-2'],
    },
    {
      name: 'listLatestStartedAssigneesByTicket (unscoped)',
      requiredIndex: 'journal_assignment_started_assignee',
      requireTempBTreeWhenDropped: true,
      sql: `SELECT j.ticket_id,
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
              LEFT JOIN assignment x ON x.id = j.assignment_id`,
      params: [],
    },
    {
      name: 'listLatestStartedAssigneesByTicket (scoped)',
      requiredIndex: 'journal_assignment_started_assignee',
      sql: `SELECT j.ticket_id,
                   json_extract(j.data, '$.assignee') AS assignee,
                   x.role AS kind
              FROM (
                SELECT ticket_id, MAX(seq) AS max_seq
                  FROM journal
                 WHERE kind = 'assignment.started'
                   AND ticket_id IS NOT NULL
                   AND ticket_id IN (?, ?)
                   AND json_extract(data, '$.assignee') IS NOT NULL
                 GROUP BY ticket_id
              ) latest
              JOIN journal j ON j.seq = latest.max_seq
              LEFT JOIN assignment x ON x.id = j.assignment_id`,
      params: ['T-1', 'T-2'],
    },
  ]

  const db = openStore(':memory:')
  try {
    seedSampleData(db)
    for (const q of queries) {
      const details = explainDetails(db, q.sql, q.params)
      assert.equal(
        details.some((d) => d.includes('USE TEMP B-TREE')),
        false,
        `expected "${q.name}" to avoid USE TEMP B-TREE, got: ${details.join(' | ')}`,
      )
      if (q.requireCovering) {
        assert.ok(
          details.some((d) => d.includes(`USING COVERING INDEX ${q.requiredIndex}`)),
          `expected "${q.name}" to use covering index ${q.requiredIndex}, got: ${details.join(' | ')}`,
        )
      } else {
        assert.ok(
          details.some((d) => d.includes(q.requiredIndex)),
          `expected "${q.name}" to use index ${q.requiredIndex}, got: ${details.join(' | ')}`,
        )
      }
    }
  } finally {
    db.close()
  }

  // Verify dropping each required index invalidates the optimized plan.
  for (const q of queries) {
    const db2 = openStore(':memory:')
    try {
      seedSampleData(db2)
      db2.exec(`DROP INDEX ${q.requiredIndex}`)
      const details = explainDetails(db2, q.sql, q.params)
      assert.equal(
        details.some((d) => d.includes(q.requiredIndex)),
        false,
        `dropped index ${q.requiredIndex} should not appear in "${q.name}" plan`,
      )
      if (q.requireCovering) {
        assert.equal(
          details.some((d) => d.includes('USING COVERING INDEX')),
          false,
          `expected "${q.name}" without ${q.requiredIndex} to lose covering index plan, got: ${details.join(' | ')}`,
        )
      }
      if (q.requireTempBTreeWhenDropped) {
        assert.ok(
          details.some((d) => d.includes('USE TEMP B-TREE')),
          `expected "${q.name}" without ${q.requiredIndex} to require USE TEMP B-TREE, got: ${details.join(' | ')}`,
        )
      }
    } finally {
      db2.close()
    }
  }
})

test('resumed session lookups drive joins from assignment via assignment_session_ref or ticket_id index followed by journal_assignment', () => {
  const sessionQueries = [
    {
      name: 'getLatestCumulativeSessionCostUsd',
      sql: `SELECT j.data
              FROM assignment a
              CROSS JOIN journal j ON j.assignment_id = a.id
             WHERE j.kind = 'assignment.ended'
               AND a.session_ref = ?
               AND json_extract(j.data, '$.usage.cumulative') = 1
               AND json_extract(j.data, '$.usage.costUsd') IS NOT NULL
             ORDER BY j.seq DESC
             LIMIT 1`,
      params: ['sess-1'],
      expectedOuterIndex: 'assignment_session_ref',
      dropInvalidatesSessionPlan: true,
    },
    {
      name: 'getLastLaunchedProfile(sessionRef)',
      sql: `SELECT json_extract(j.data, '$.profile') AS profile
              FROM assignment x
              CROSS JOIN journal j ON j.assignment_id = x.id
             WHERE j.kind = 'assignment.launched'
               AND json_extract(j.data, '$.profile') IS NOT NULL
               AND x.session_ref = ? AND x.role = ?
             ORDER BY j.seq DESC
             LIMIT 1`,
      params: ['sess-1', 'work'],
      expectedOuterIndex: 'assignment_session_ref',
      dropInvalidatesSessionPlan: true,
    },
    {
      name: 'getLastLaunchedProfile(ticketId)',
      sql: `SELECT json_extract(j.data, '$.profile') AS profile
              FROM assignment x
              CROSS JOIN journal j ON j.assignment_id = x.id
             WHERE j.kind = 'assignment.launched'
               AND json_extract(j.data, '$.profile') IS NOT NULL
               AND x.ticket_id = ? AND x.role = ?
             ORDER BY j.seq DESC
             LIMIT 1`,
      params: ['T-1', 'work'],
      expectedOuterIndex: 'assignment_ticket_',
      dropInvalidatesSessionPlan: false,
    },
  ]

  const db = openStore(':memory:')
  try {
    seedSampleData(db)
    for (const q of sessionQueries) {
      const details = explainDetails(db, q.sql, q.params)
      const outerIdx = details.findIndex(
        (d) => d.includes('SEARCH ') && d.includes(q.expectedOuterIndex),
      )
      const innerIdx = details.findIndex((d) =>
        d.includes('SEARCH j USING INDEX journal_assignment (assignment_id=?)'),
      )
      assert.ok(
        outerIdx >= 0,
        `expected "${q.name}" to search assignment using ${q.expectedOuterIndex}, got: ${details.join(' | ')}`,
      )
      assert.ok(
        innerIdx > outerIdx,
        `expected "${q.name}" to probe journal_assignment after assignment search, got: ${details.join(' | ')}`,
      )
      assert.equal(
        details.some((d) => d.includes('journal_kind')),
        false,
        `expected "${q.name}" not to scan journal_kind, got: ${details.join(' | ')}`,
      )
    }

    // Dropping assignment_session_ref must invalidate both sessionRef query plans.
    db.exec('DROP INDEX assignment_session_ref')
    for (const q of sessionQueries) {
      if (!q.dropInvalidatesSessionPlan) continue
      const details = explainDetails(db, q.sql, q.params)
      assert.equal(
        details.some((d) => d.includes('assignment_session_ref')),
        false,
        `dropped index assignment_session_ref should not appear in "${q.name}" plan`,
      )
      assert.equal(
        hasUnindexedFullScan(details),
        true,
        `expected "${q.name}" without assignment_session_ref to revert to unindexed SCAN on assignment, got: ${details.join(' | ')}`,
      )
    }
  } finally {
    db.close()
  }
})

function seedSessionHistory(db: Db, count: number): void {
  const baseAt = 1_700_000_000_000
  db.exec('BEGIN')
  const insAssign = db.prepare(
    'INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, failure, ended_reason, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  )
  const insJournal = db.prepare(
    'INSERT INTO journal (at, kind, trigger_id, ticket_id, assignment_id, ref, data) VALUES (?, ?, ?, ?, ?, ?, ?)',
  )
  for (let i = 1; i <= count; i++) {
    const tid = `T-hist-${i}`
    const aId = `A-hist-${i}`
    const sessionRef = i % 10 === 0 ? null : `sess-${i}`
    insAssign.run(
      aId,
      tid,
      'ended',
      'work',
      'work',
      '[]',
      sessionRef,
      1,
      1,
      null,
      'completed',
      baseAt + i,
    )
    insJournal.run(
      baseAt + i,
      'assignment.launched',
      null,
      tid,
      aId,
      null,
      JSON.stringify({ profile: `profile-${i % 4}` }),
    )
    insJournal.run(
      baseAt + i + 1,
      'assignment.ended',
      null,
      tid,
      aId,
      null,
      JSON.stringify({ usage: { cumulative: true, costUsd: i * 0.01 } }),
    )
  }
  // Add a second resumed turn for the oldest session (sess-1), plus a non-cumulative ended event
  // and a review-role launch on the same session to verify tie-breaking and role filtering.
  insAssign.run(
    'A-hist-1-turn2',
    'T-hist-1',
    'ended',
    'work',
    'follow-up',
    '[]',
    'sess-1',
    1,
    2,
    null,
    'completed',
    baseAt + count + 10,
  )
  insJournal.run(
    baseAt + count + 10,
    'assignment.launched',
    null,
    'T-hist-1',
    'A-hist-1-turn2',
    null,
    JSON.stringify({ profile: 'profile-resumed' }),
  )
  insJournal.run(
    baseAt + count + 11,
    'assignment.ended',
    null,
    'T-hist-1',
    'A-hist-1-turn2',
    null,
    JSON.stringify({ usage: { cumulative: true, costUsd: 1.25 } }),
  )
  insJournal.run(
    baseAt + count + 12,
    'assignment.ended',
    null,
    'T-hist-1',
    'A-hist-1-turn2',
    null,
    JSON.stringify({ usage: { cumulative: false, costUsd: 9.99 } }),
  )
  insAssign.run(
    'A-hist-1-review',
    'T-hist-1',
    'ended',
    'review',
    'review',
    '[]',
    'sess-1',
    1,
    1,
    null,
    'completed',
    baseAt + count + 13,
  )
  insJournal.run(
    baseAt + count + 13,
    'assignment.launched',
    null,
    'T-hist-1',
    'A-hist-1-review',
    null,
    JSON.stringify({ profile: 'profile-reviewer' }),
  )
  db.exec('COMMIT')
}

test('resumed session lookups preserve exact results and keep latency flat as history grows', () => {
  const legacyCostSql = `SELECT j.data
                           FROM journal j
                           JOIN assignment a ON a.id = j.assignment_id
                          WHERE j.kind = 'assignment.ended'
                            AND a.session_ref = ?
                            AND json_extract(j.data, '$.usage.cumulative') = 1
                            AND json_extract(j.data, '$.usage.costUsd') IS NOT NULL
                          ORDER BY j.seq DESC
                          LIMIT 1`
  const legacyProfileSql = `SELECT json_extract(j.data, '$.profile') AS profile
                              FROM journal j
                              JOIN assignment x ON x.id = j.assignment_id
                             WHERE j.kind = 'assignment.launched'
                               AND json_extract(j.data, '$.profile') IS NOT NULL
                               AND x.session_ref = ? AND x.role = ?
                             ORDER BY j.seq DESC
                             LIMIT 1`

  const measureAtScale = (count: number) => {
    const db = openStore(':memory:')
    try {
      seedSessionHistory(db, count)
      const latestSession = `sess-${count - 1}`
      const oldestSession = 'sess-1'
      const missingSession = 'sess-does-not-exist'

      // Verify exact functional results for latest, oldest (multi-turn), missing, and ticketId lookups.
      assert.equal(getLatestCumulativeSessionCostUsd(db, oldestSession), 1.25)
      assert.equal(getLatestCumulativeSessionCostUsd(db, latestSession), (count - 1) * 0.01)
      assert.equal(getLatestCumulativeSessionCostUsd(db, missingSession), undefined)

      assert.equal(
        getLastLaunchedProfile(db, { sessionRef: oldestSession, role: 'work' }),
        'profile-resumed',
      )
      assert.equal(
        getLastLaunchedProfile(db, { sessionRef: oldestSession, role: 'review' }),
        'profile-reviewer',
      )
      assert.equal(
        getLastLaunchedProfile(db, { sessionRef: latestSession, role: 'work' }),
        `profile-${(count - 1) % 4}`,
      )
      assert.equal(
        getLastLaunchedProfile(db, { sessionRef: missingSession, role: 'work' }),
        undefined,
      )
      assert.equal(
        getLastLaunchedProfile(db, { ticketId: 'T-hist-1', role: 'work' }),
        'profile-resumed',
      )
      assert.equal(
        getLastLaunchedProfile(db, { ticketId: 'T-hist-1', role: 'review' }),
        'profile-reviewer',
      )

      // Confirm parity with legacy journal-driven query on oldest, latest, and missing sessions.
      const legacyCostStmt = db.prepare(legacyCostSql)
      const legacyProfileStmt = db.prepare(legacyProfileSql)
      for (const sRef of [oldestSession, latestSession, missingSession]) {
        const legacyCostRow = legacyCostStmt.get(sRef) as { data: string } | undefined
        const expectedCost = legacyCostRow
          ? (JSON.parse(legacyCostRow.data) as { usage: { costUsd: number } }).usage.costUsd
          : undefined
        assert.equal(getLatestCumulativeSessionCostUsd(db, sRef), expectedCost)

        const legacyProfileRow = legacyProfileStmt.get(sRef, 'work') as
          | { profile: string }
          | undefined
        assert.equal(
          getLastLaunchedProfile(db, { sessionRef: sRef, role: 'work' }),
          legacyProfileRow?.profile,
        )
      }

      // Measure combined lookup latency for an old session (worst case for journal_kind scans).
      const targetSession = 'sess-2'
      const iterations = 20
      const startOpt = performance.now()
      for (let i = 0; i < iterations; i++) {
        getLastLaunchedProfile(db, { sessionRef: targetSession, role: 'work' })
        getLatestCumulativeSessionCostUsd(db, targetSession)
      }
      const optMs = (performance.now() - startOpt) / iterations

      const startLegacy = performance.now()
      for (let i = 0; i < iterations; i++) {
        legacyProfileStmt.get(targetSession, 'work')
        legacyCostStmt.get(targetSession)
      }
      const legacyMs = (performance.now() - startLegacy) / iterations

      return { optMs, legacyMs }
    } finally {
      db.close()
    }
  }

  const small = measureAtScale(300)
  const large = measureAtScale(3000)

  // At 3,000 assignments, the indexed assignment-driven joins must be substantially faster than
  // the legacy journal_kind scan and stay well under 2 ms per combined lookup.
  assert.ok(
    large.optMs < large.legacyMs,
    `expected indexed CROSS JOIN (${large.optMs.toFixed(3)}ms) to be faster than legacy journal scan (${large.legacyMs.toFixed(3)}ms) at N=3000`,
  )
  assert.ok(
    large.optMs < 2,
    `expected combined indexed lookup at N=3000 to stay flat (<2ms), got ${large.optMs.toFixed(3)}ms (N=300 was ${small.optMs.toFixed(3)}ms)`,
  )
})
