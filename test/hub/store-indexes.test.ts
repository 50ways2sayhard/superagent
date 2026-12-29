import { test } from 'node:test'
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import { tempDir } from '../support/tmp.ts'

const REQUIRED_INDEXES = [
  'assignment_ticket_created',
  'assignment_ticket_latest',
  'assignment_ticket_status',
  'assignment_status_created',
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
      `expected "listTicketInspectRows(unarchived)" to use partial index ticket_unarchived_created_id, got: ${unarchivedDetails.join(' | ')}`,
    )
    assert.equal(
      unarchivedDetails.some((d) => d.includes('USE TEMP B-TREE FOR ORDER BY')),
      false,
      `expected "listTicketInspectRows(unarchived)" to avoid USE TEMP B-TREE FOR ORDER BY, got: ${unarchivedDetails.join(' | ')}`,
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
      name: 'listTicketInspectRows',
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
