import { test } from 'node:test'
import assert from 'node:assert/strict'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import {
  attachConversationTicketId,
  conversationToFilter,
  countOlderConversationRows,
  insertConversationEntry,
  listUserFacingMainConversationTextsSince,
} from '../../src/hub/repos/conversations.ts'
import { insertProposal, listProposalActorsByIds } from '../../src/hub/repos/control-proposals.ts'
import { getTriggerActorLogin, listTriggerActorLoginsByIds } from '../../src/hub/repos/triggers.ts'
import { metrics } from '../../src/hub/inspect/usage.ts'
import {
  appendConversation,
  conversationItemByIdForOwner,
  readConversationPage,
} from '../../src/hub/store/conversation.ts'
import { tempDir } from '../support/tmp.ts'

function explainDetails(db: Db, sql: string, params: (string | number)[] = []): string[] {
  const rows = db.prepare(`EXPLAIN QUERY PLAN ${sql}`).all(...params) as { detail: string }[]
  return rows.map((r) => r.detail)
}

function hasUnindexedTableScan(details: string[], table: string): boolean {
  return details.some(
    (d) => new RegExp(`^SCAN ${table}\\b`).test(d) && !d.includes('USING COVERING INDEX'),
  )
}

test('EXPLAIN QUERY PLAN uses indexed SEARCH for scoped pagination, countOlderConversationRows, and trigger fallbacks', () => {
  const db = openStore(':memory:')
  try {
    const baseAt = 1_700_000_000_000
    db.exec('BEGIN')
    db.prepare(
      `INSERT INTO plan (id, session_id, slug, title, summary, body_markdown, status, planning_ticket_id, initiator, version, sync_to_project_file, created_at, updated_at)
       VALUES (1, 'plan-sess-1', 'alpha', 'Alpha Plan', 'sum', '', 2, 'T-PLAN-0', 'alice', 1, 0, ?, ?)`,
    ).run(baseAt, baseAt)
    for (let i = 1; i <= 20; i++) {
      const tid = `T-${i}`
      const trId = `TR-${i}`
      db.prepare(
        `INSERT INTO ticket (id, short_name, mandate, channel, follows, phase, plan_id, created_at)
         VALUES (?, ?, '{}', 'gui', '[]', 'working', ?, ?)`,
      ).run(tid, `ticket-${i}`, i <= 5 ? 1 : null, baseAt + i)
      db.prepare(
        `INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, note, ticket_id, policy_version, candidate, at)
         VALUES (?, 'gui:main', 'explicit', 'main_session', 'accept', NULL, ?, 'v1', '{}', ?)`,
      ).run(trId, tid, baseAt + i)
      db.prepare(
        `INSERT INTO input (ticket_id, trigger_id, item, assignment_id)
         VALUES (?, ?, '{}', NULL)`,
      ).run(tid, trId)
      insertConversationEntry(
        db,
        {
          speaker: i % 2 === 0 ? 'person' : 'router',
          author: i % 2 === 0 ? 'alice' : 'router',
          to: i % 3 === 0 ? 'plan:1' : i % 3 === 1 ? tid : 'main',
          ticketId: tid,
          triggerId: trId,
          text: `msg-${i}`,
        },
        baseAt + i,
      )
    }
    db.exec('COMMIT')

    // 1. main scope pagination + countOlderConversationRows
    const mainFilter = conversationToFilter('main')
    const mainPagePlan = explainDetails(
      db,
      `SELECT id, body, at FROM conversation WHERE id < ? AND ${mainFilter.clause} ORDER BY id DESC LIMIT ?`,
      [15, ...mainFilter.params, 10],
    )
    assert.equal(
      hasUnindexedTableScan(mainPagePlan, 'conversation'),
      false,
      mainPagePlan.join(' | '),
    )
    assert.ok(
      mainPagePlan.some(
        (d) => d.includes('SEARCH conversation USING') && d.includes('conversation_by_to'),
      ),
    )

    const mainOlderPlan = explainDetails(
      db,
      `SELECT COUNT(*) AS n FROM conversation WHERE id < ? AND ${mainFilter.clause}`,
      [15, ...mainFilter.params],
    )
    assert.equal(
      hasUnindexedTableScan(mainOlderPlan, 'conversation'),
      false,
      mainOlderPlan.join(' | '),
    )
    assert.ok(
      mainOlderPlan.some(
        (d) => d.includes('SEARCH conversation USING') && d.includes('conversation_by_to'),
      ),
    )

    // 2. ticket scope pagination + countOlderConversationRows
    const ticketFilter = conversationToFilter('T-1')
    const ticketPagePlan = explainDetails(
      db,
      `SELECT id, body, at FROM conversation WHERE id < ? AND ${ticketFilter.clause} ORDER BY id DESC LIMIT ?`,
      [15, ...ticketFilter.params, 10],
    )
    assert.equal(
      hasUnindexedTableScan(ticketPagePlan, 'conversation'),
      false,
      ticketPagePlan.join(' | '),
    )
    assert.ok(
      ticketPagePlan.some(
        (d) => d.includes('SEARCH conversation USING') && d.includes('conversation_by_to'),
      ),
    )

    const ticketOlderPlan = explainDetails(
      db,
      `SELECT COUNT(*) AS n FROM conversation WHERE id < ? AND ${ticketFilter.clause}`,
      [15, ...ticketFilter.params],
    )
    assert.equal(
      hasUnindexedTableScan(ticketOlderPlan, 'conversation'),
      false,
      ticketOlderPlan.join(' | '),
    )
    assert.ok(
      ticketOlderPlan.some(
        (d) => d.includes('SEARCH conversation USING') && d.includes('conversation_by_to'),
      ),
    )

    // 3. plan:<id> scope pagination + countOlderConversationRows
    const planFilter = conversationToFilter('plan:1')
    const planPagePlan = explainDetails(
      db,
      `SELECT id, body, at FROM conversation WHERE id < ? AND ${planFilter.clause} ORDER BY id DESC LIMIT ?`,
      [15, ...planFilter.params, 10],
    )
    assert.equal(
      hasUnindexedTableScan(planPagePlan, 'conversation'),
      false,
      planPagePlan.join(' | '),
    )
    assert.ok(planPagePlan.some((d) => d.includes('conversation_by_to')))
    assert.ok(planPagePlan.some((d) => d.includes('conversation_by_speaker_ticket')))

    const planOlderPlan = explainDetails(
      db,
      `SELECT COUNT(*) AS n FROM conversation WHERE id < ? AND ${planFilter.clause}`,
      [15, ...planFilter.params],
    )
    assert.equal(
      hasUnindexedTableScan(planOlderPlan, 'conversation'),
      false,
      planOlderPlan.join(' | '),
    )
    assert.ok(planOlderPlan.some((d) => d.includes('conversation_by_to')))
    assert.ok(planOlderPlan.some((d) => d.includes('conversation_by_speaker_ticket')))

    // 3b. id > ? long-poll query plans across main, ticket, and plan:<id> scopes
    for (const [label, filter] of [
      ['main', mainFilter],
      ['ticket', ticketFilter],
      ['plan:1', planFilter],
    ] as const) {
      const pollPlan = explainDetails(
        db,
        `SELECT id, body, at FROM conversation WHERE id > ? AND ${filter.clause} ORDER BY id ASC LIMIT ?`,
        [5, ...filter.params, 10],
      )
      assert.equal(
        hasUnindexedTableScan(pollPlan, 'conversation'),
        false,
        `${label}: ${pollPlan.join(' | ')}`,
      )
      assert.ok(
        pollPlan.some((d) => d.includes('conversation_by_to')),
        `${label}: ${pollPlan.join(' | ')}`,
      )
    }

    // 3c. conversation_by_trigger_speaker query plans
    const routerTriggerPlan = explainDetails(
      db,
      "SELECT 1 FROM conversation WHERE trigger_id = ? AND speaker = 'router' LIMIT 1",
      ['TR-1'],
    )
    assert.equal(
      hasUnindexedTableScan(routerTriggerPlan, 'conversation'),
      false,
      routerTriggerPlan.join(' | '),
    )
    assert.ok(
      routerTriggerPlan.some(
        (d) =>
          d.includes('SEARCH conversation USING') && d.includes('conversation_by_trigger_speaker'),
      ),
      routerTriggerPlan.join(' | '),
    )

    const latestPersonTriggerPlan = explainDetails(
      db,
      "SELECT id, body FROM conversation WHERE trigger_id = ? AND speaker = 'person' ORDER BY id DESC LIMIT 1",
      ['TR-2'],
    )
    assert.equal(
      hasUnindexedTableScan(latestPersonTriggerPlan, 'conversation'),
      false,
      latestPersonTriggerPlan.join(' | '),
    )
    assert.ok(
      latestPersonTriggerPlan.some(
        (d) =>
          d.includes('SEARCH conversation USING') && d.includes('conversation_by_trigger_speaker'),
      ),
      latestPersonTriggerPlan.join(' | '),
    )

    // 3d. searchConversationFts() pins conversation_fts as the driving table via CROSS JOIN
    for (const [label, extraWhere, extraParams] of [
      ['main', mainFilter.clause, mainFilter.params],
      ['plan:1', planFilter.clause, planFilter.params],
      ['speaker', 'c.speaker = ?', ['person']],
    ] as const) {
      const ftsWhere = label === 'speaker' ? extraWhere : conversationToFilter(label, 'c').clause
      const ftsPlan = explainDetails(
        db,
        `SELECT c.id FROM conversation_fts CROSS JOIN conversation c ON c.id = conversation_fts.rowid WHERE conversation_fts MATCH ? AND ${ftsWhere} ORDER BY bm25(conversation_fts) ASC, c.id DESC LIMIT ?`,
        ['msg', ...extraParams, 20],
      )
      assert.ok(
        ftsPlan[0]?.includes('SCAN conversation_fts VIRTUAL TABLE INDEX'),
        `expected conversation_fts to drive FTS join for ${label}, got: ${ftsPlan.join(' | ')}`,
      )
      assert.ok(
        ftsPlan.some((d) => d.includes('SEARCH c USING INTEGER PRIMARY KEY (rowid=?)')),
        `expected PK lookup on c for ${label}, got: ${ftsPlan.join(' | ')}`,
      )
    }

    // 3e. speaker-only ORDER BY id DESC LIMIT queries avoid temp B-tree sort via +speaker
    const routerMsgPlan = explainDetails(
      db,
      "SELECT 1 FROM conversation WHERE +speaker = 'router' AND json_extract(body, '$.text') = ? ORDER BY id DESC LIMIT 1",
      ['msg-1'],
    )
    assert.equal(
      routerMsgPlan.some((d) => d.includes('USE TEMP B-TREE FOR ORDER BY')),
      false,
      routerMsgPlan.join(' | '),
    )
    assert.equal(
      routerMsgPlan.some((d) => d.includes('conversation_by_speaker_ticket')),
      false,
      routerMsgPlan.join(' | '),
    )

    const recentHumanPlan = explainDetails(
      db,
      "SELECT id, at, body FROM conversation WHERE at >= ? AND +speaker = 'person' ORDER BY id DESC LIMIT ?",
      [baseAt, 20],
    )
    assert.equal(
      recentHumanPlan.some((d) => d.includes('USE TEMP B-TREE FOR ORDER BY')),
      false,
      recentHumanPlan.join(' | '),
    )
    assert.equal(
      recentHumanPlan.some((d) => d.includes('conversation_by_speaker_ticket')),
      false,
      recentHumanPlan.join(' | '),
    )

    // 4. trigger-to-ticket fallback queries on decision and input (single and batched IN)
    const decisionPlan = explainDetails(
      db,
      'SELECT trigger_id, ticket_id FROM decision WHERE trigger_id IN (?, ?) AND ticket_id IS NOT NULL ORDER BY id DESC',
      ['TR-1', 'TR-2'],
    )
    assert.equal(hasUnindexedTableScan(decisionPlan, 'decision'), false, decisionPlan.join(' | '))
    assert.ok(decisionPlan.some((d) => d.includes('SEARCH decision USING INDEX decision_trigger')))

    const inputPlan = explainDetails(
      db,
      'SELECT trigger_id, ticket_id FROM input WHERE trigger_id IN (?, ?) ORDER BY id ASC',
      ['TR-1', 'TR-2'],
    )
    assert.equal(hasUnindexedTableScan(inputPlan, 'input'), false, inputPlan.join(' | '))
    assert.ok(inputPlan.some((d) => d.includes('SEARCH input USING INDEX input_trigger')))
  } finally {
    db.close()
  }
})

test('legacy DB migration backfills materialized columns idempotently, stays readOnly-safe, and preserves exact scope pagination', () => {
  const dir = tempDir('sa-conv-migrate-')
  const dbPath = join(dir, 'hub.db')
  const baseAt = 1_700_000_000_000

  // Create a legacy DB where `conversation` only has (id, body, at) and no secondary indexes.
  const legacy = new DatabaseSync(dbPath)
  legacy.exec(`
    CREATE TABLE ticket (
      id TEXT PRIMARY KEY,
      short_name TEXT NOT NULL,
      mandate TEXT NOT NULL,
      channel TEXT NOT NULL,
      follows TEXT NOT NULL DEFAULT '[]',
      ended TEXT,
      archived TEXT,
      phase TEXT,
      placement TEXT,
      plan_id INTEGER,
      plan_step_id INTEGER,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE plan (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      slug TEXT NOT NULL UNIQUE,
      title TEXT NOT NULL,
      summary TEXT NOT NULL DEFAULT '',
      body_markdown TEXT NOT NULL DEFAULT '',
      status INTEGER NOT NULL DEFAULT 0,
      project_name TEXT,
      planning_ticket_id TEXT,
      initiator TEXT NOT NULL,
      version INTEGER NOT NULL DEFAULT 1,
      sync_to_project_file INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    );
    CREATE TABLE conversation (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      body TEXT NOT NULL,
      at INTEGER NOT NULL
    );
    CREATE TABLE decision (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      trigger_id TEXT NOT NULL,
      ticket_id TEXT
    );
    CREATE TABLE input (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      ticket_id TEXT NOT NULL,
      trigger_id TEXT
    );
    CREATE INDEX conversation_to ON conversation (json_extract(body, '$.to'), id);
    CREATE INDEX conversation_trigger ON conversation (json_extract(body, '$.triggerId'), id);
  `)
  legacy
    .prepare(
      `INSERT INTO plan (id, slug, title, summary, body_markdown, status, planning_ticket_id, initiator, version, sync_to_project_file, created_at, updated_at)
       VALUES (7, 'roadmap', 'Roadmap', 'sum', '', 2, 'T-PLAN-7', 'alice', 1, 0, ?, ?)`,
    )
    .run(baseAt, baseAt)
  legacy
    .prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, plan_id, created_at)
       VALUES ('T-EXEC-1', 'exec-1', '{}', 'gui', 7, ?),
              ('T-OTHER', 'other', '{}', 'gui', NULL, ?)`,
    )
    .run(baseAt, baseAt)

  const legacyRows = [
    // Implicit main (no `to`)
    { speaker: 'person', author: 'alice', triggerId: 'tr-1', text: 'main implicit 1' },
    // Explicit main
    { speaker: 'router', author: 'router', to: 'main', text: 'main explicit 2' },
    // Person message in main linked to plan execution ticket (should appear in BOTH main and plan:7)
    {
      speaker: 'person',
      author: 'alice',
      to: 'main',
      ticketId: 'T-EXEC-1',
      triggerId: 'tr-2',
      text: 'person exec 3',
    },
    // Person message in main linked to planning ticket (should appear in BOTH main and plan:7)
    {
      speaker: 'person',
      author: 'alice',
      ticketId: 'T-PLAN-7',
      triggerId: 'tr-3',
      text: 'person planning 4',
    },
    // Direct plan:7 message
    { speaker: 'router', author: 'router', to: 'plan:7', text: 'plan direct 5' },
    // Another direct plan:7 message
    {
      speaker: 'role',
      author: 'coder',
      role: 'coder',
      to: 'plan:7',
      ticketId: 'T-EXEC-1',
      text: 'plan role 6',
    },
    // Custom ticket scope messages
    { speaker: 'person', author: 'alice', to: 'T-OTHER', triggerId: 'tr-4', text: 'ticket msg 7' },
    {
      speaker: 'role',
      author: 'coder',
      to: 'T-OTHER',
      ticketId: 'T-OTHER',
      text: 'ticket reply 8',
    },
    {
      speaker: 'person',
      author: 'alice',
      to: 'T-OTHER',
      triggerId: 'tr-5',
      text: 'ticket follow 9',
    },
    // Another main message
    { speaker: 'router', author: 'router', to: 'main', text: 'main explicit 10' },
  ]
  const ins = legacy.prepare('INSERT INTO conversation (body, at) VALUES (?, ?)')
  legacyRows.forEach((entry, idx) => {
    ins.run(JSON.stringify(entry), baseAt + idx * 1000)
  })

  // Capture expected pre-migration legacy json_extract results for each scope.
  const legacyQuery = (where: string, params: (string | number)[], limit: number) => {
    const all = legacy
      .prepare(`SELECT id, body FROM conversation WHERE ${where} ORDER BY id DESC LIMIT ?`)
      .all(...params, limit + 1) as { id: number; body: string }[]
    const hasMore = all.length > limit
    const sliced = all.slice(0, limit).reverse()
    const remainingOlder =
      hasMore && sliced.length > 0
        ? (
            legacy
              .prepare(`SELECT COUNT(*) AS n FROM conversation WHERE id < ? AND ${where}`)
              .get(sliced[0].id, ...params) as { n: number }
          ).n
        : 0
    return { ids: sliced.map((r) => r.id), hasMore, remainingOlder }
  }

  const expectedMain = legacyQuery(
    "(json_extract(body, '$.to') IS NULL OR json_extract(body, '$.to') = 'main')",
    [],
    3,
  )
  const expectedPlan = legacyQuery(
    "(json_extract(body, '$.to') = ? OR (json_extract(body, '$.speaker') = 'person' AND (json_extract(body, '$.ticketId') IN (SELECT id FROM ticket WHERE plan_id = ?) OR json_extract(body, '$.ticketId') = (SELECT planning_ticket_id FROM plan WHERE id = ?))))",
    ['plan:7', 7, 7],
    2,
  )
  const expectedTicket = legacyQuery("json_extract(body, '$.to') = ?", ['T-OTHER'], 2)
  legacy.close()

  // Read-only open must not fail or mutate schema on legacy DB, and read queries must work via json_extract fallback.
  const ro = openStore(dbPath, { readOnly: true })
  try {
    const roCols = (ro.prepare('PRAGMA table_info(conversation)').all() as { name: string }[]).map(
      (c) => c.name,
    )
    assert.equal(roCols.includes('target_to'), false)

    const roInc1 = listUserFacingMainConversationTextsSince(ro, 0)
    assert.deepEqual(roInc1.texts, ['main explicit 2', 'main explicit 10'])
    assert.ok(roInc1.lastId > 0)
    const roInc2 = listUserFacingMainConversationTextsSince(ro, roInc1.lastId)
    assert.deepEqual(roInc2, { lastId: roInc1.lastId, texts: [] })

    const roMainPage = readConversationPage(ro, { to: 'main', limit: 3 })
    assert.deepEqual(
      roMainPage.items.map((i) => i.id),
      expectedMain.ids,
    )
    assert.equal(roMainPage.hasMore, expectedMain.hasMore)
    assert.equal(roMainPage.remainingOlder, expectedMain.remainingOlder)

    const roPlanPage = readConversationPage(ro, { to: 'plan:7', limit: 2 })
    assert.deepEqual(
      roPlanPage.items.map((i) => i.id),
      expectedPlan.ids,
    )
    assert.equal(roPlanPage.hasMore, expectedPlan.hasMore)
    assert.equal(roPlanPage.remainingOlder, expectedPlan.remainingOlder)

    const roTicketPage = readConversationPage(ro, { to: 'T-OTHER', limit: 2 })
    assert.deepEqual(
      roTicketPage.items.map((i) => i.id),
      expectedTicket.ids,
    )
    assert.equal(roTicketPage.hasMore, expectedTicket.hasMore)
    assert.equal(roTicketPage.remainingOlder, expectedTicket.remainingOlder)
  } finally {
    ro.close()
  }

  // Writable open migrates and backfills atomically, and drops superseded expression indexes.
  const db = openStore(dbPath)
  try {
    const migratedIndexes = new Set(
      (
        db.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
          name: string
        }[]
      ).map((r) => r.name),
    )
    assert.equal(migratedIndexes.has('conversation_to'), false)
    assert.equal(migratedIndexes.has('conversation_trigger'), false)
    assert.ok(migratedIndexes.has('conversation_by_to'))
    assert.ok(migratedIndexes.has('conversation_by_speaker_ticket'))
    assert.ok(migratedIndexes.has('conversation_by_trigger_speaker'))

    const mainPage = readConversationPage(db, { to: 'main', limit: 3 })
    assert.deepEqual(
      mainPage.items.map((i) => i.id),
      expectedMain.ids,
    )
    assert.equal(mainPage.hasMore, expectedMain.hasMore)
    assert.equal(mainPage.remainingOlder, expectedMain.remainingOlder)

    const planPage = readConversationPage(db, { to: 'plan:7', limit: 2 })
    assert.deepEqual(
      planPage.items.map((i) => i.id),
      expectedPlan.ids,
    )
    assert.equal(planPage.hasMore, expectedPlan.hasMore)
    assert.equal(planPage.remainingOlder, expectedPlan.remainingOlder)

    const ticketPage = readConversationPage(db, { to: 'T-OTHER', limit: 2 })
    assert.deepEqual(
      ticketPage.items.map((i) => i.id),
      expectedTicket.ids,
    )
    assert.equal(ticketPage.hasMore, expectedTicket.hasMore)
    assert.equal(ticketPage.remainingOlder, expectedTicket.remainingOlder)

    // Verify attachConversationTicketId keeps ticket_id column in sync with body so plan:<id> sees it immediately.
    attachConversationTicketId(db, 'tr-1', 'T-EXEC-1')
    const updatedRow = db
      .prepare(
        "SELECT ticket_id, json_extract(body, '$.ticketId') AS body_tid FROM conversation WHERE trigger_id = 'tr-1'",
      )
      .get() as {
      ticket_id: string | null
      body_tid: string | null
    }
    assert.equal(updatedRow.ticket_id, 'T-EXEC-1')
    assert.equal(updatedRow.body_tid, 'T-EXEC-1')
    assert.equal(countOlderConversationRows(db, 100, 'plan:7'), 5)

    // Verify AFTER INSERT trigger syncs raw inserts and normalizes empty strings to NULL / 'main'.
    const rawId1 = Number(
      db.prepare('INSERT INTO conversation (body, at) VALUES (?, ?)').run(
        JSON.stringify({
          speaker: 'person',
          to: ' plan:7 ',
          ticketId: 'T-EXEC-1',
          triggerId: 'tr-raw-1',
          text: 'raw',
        }),
        baseAt + 50_000,
      ).lastInsertRowid,
    )
    const rawRow1 = db
      .prepare('SELECT target_to, speaker, ticket_id, trigger_id FROM conversation WHERE id = ?')
      .get(rawId1) as {
      target_to: string
      speaker: string | null
      ticket_id: string | null
      trigger_id: string | null
    }
    assert.deepEqual(
      { ...rawRow1 },
      {
        target_to: 'plan:7',
        speaker: 'person',
        ticket_id: 'T-EXEC-1',
        trigger_id: 'tr-raw-1',
      },
    )

    const rawId2 = Number(
      db.prepare('INSERT INTO conversation (body, at) VALUES (?, ?)').run(
        JSON.stringify({
          speaker: '',
          to: '   ',
          ticketId: '',
          triggerId: '',
          text: 'empty fields',
        }),
        baseAt + 51_000,
      ).lastInsertRowid,
    )
    const rawRow2 = db
      .prepare('SELECT target_to, speaker, ticket_id, trigger_id FROM conversation WHERE id = ?')
      .get(rawId2) as {
      target_to: string
      speaker: string | null
      ticket_id: string | null
      trigger_id: string | null
    }
    assert.deepEqual(
      { ...rawRow2 },
      {
        target_to: 'main',
        speaker: null,
        ticket_id: null,
        trigger_id: null,
      },
    )
  } finally {
    db.close()
  }

  // Re-opening is idempotent and preserves all migrated data.
  const reopened = openStore(dbPath)
  try {
    const mainPage2 = readConversationPage(reopened, { to: 'main', limit: 3 })
    assert.deepEqual(
      mainPage2.items.map((i) => i.id),
      [...expectedMain.ids.slice(1), 12],
    )
  } finally {
    reopened.close()
  }
})

test('hydrateConversationRows executes a bounded batch query count on 500 mixed/repeated/distinct rows (including >400 ID chunking)', () => {
  const db = openStore(':memory:')
  try {
    const baseAt = 1_700_000_000_000
    const now = baseAt + 10_000

    // Seed 2 plans (plan 1 with 2 steps + 3 execution tickets (1 ended) + 1 planning ticket; plan 2 with 1 step)
    db.exec('BEGIN')
    db.prepare(
      `INSERT INTO plan (id, session_id, slug, title, summary, body_markdown, status, planning_ticket_id, initiator, version, sync_to_project_file, created_at, updated_at)
       VALUES (1, 'ps-1', 'plan-one', 'Plan One', 'summary 1', '', 2, 'T-PLAN-1', 'alice', 3, 0, ?, ?),
              (2, 'ps-2', 'plan-two', 'Plan Two', 'summary 2', '', 1, NULL, 'alice', 1, 0, ?, ?)`,
    ).run(baseAt, baseAt, baseAt, baseAt)
    db.prepare(
      `INSERT INTO plan_step (id, plan_id, step_key, sort_order, title, description)
       VALUES (10, 1, 'step-a', 1, 'Step A', ''),
              (11, 1, 'step-b', 2, 'Step B', ''),
              (12, 2, 'step-c', 1, 'Step C', '')`,
    ).run()

    // Seed 450 distinct tickets (to force chunked IN (...) > 400!), plus triggers, decisions, inputs, titles, proposals, questions, snoozes.
    const insTicket = db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, plan_id, plan_step_id, created_at)
       VALUES (?, ?, '{}', 'gui', '[]', ?, NULL, ?, ?, ?, ?, ?)`,
    )
    const insState = db.prepare('INSERT INTO hub_state (key, value) VALUES (?, ?)')
    const insDec = db.prepare(
      `INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, note, ticket_id, policy_version, candidate, at)
       VALUES (?, 'gui:main', 'explicit', 'main_session', 'accept', NULL, ?, 'v1', '{}', ?)`,
    )
    const insInput = db.prepare(
      'INSERT INTO input (ticket_id, trigger_id, item, assignment_id) VALUES (?, ?, ?, NULL)',
    )
    const insProp = db.prepare(
      `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at, resolved_at, resolved_by)
       VALUES (?, 'tr-p', 'alice', 'roles', 'save', 'L1', 'prop', '{}', '{}', ?, ?, ?, ?, ?)`,
    )
    const insQ = db.prepare(
      `INSERT INTO user_question (id, caller_kind, role, ticket_id, plan_id, channel_to, initiator, title, questions_json, status, answers_json, answered_by, answered_at, created_at)
       VALUES (?, 'role', 'coder', ?, ?, 'main', 'alice', 'Q?', '[{"id":"q1","prompt":"Pick"}]', ?, ?, ?, ?, ?)`,
    )

    // Planning ticket for plan 1 (must be excluded from plan 1 execution ticket counts)
    insTicket.run(
      'T-PLAN-1',
      'planning',
      null,
      'working',
      JSON.stringify({ role: 'planner' }),
      1,
      null,
      baseAt,
    )

    for (let i = 1; i <= 450; i++) {
      const tid = `T-${i}`
      const isPlan1Exec = i <= 3
      const ended = i === 1 ? 'done' : null
      insTicket.run(
        tid,
        `short-${i}`,
        ended,
        i === 1 ? 'ended' : 'person/review',
        JSON.stringify({ role: 'coder', project: 'core' }),
        isPlan1Exec ? 1 : i === 4 ? 2 : null,
        i === 2 ? 10 : null,
        baseAt + i,
      )
      insState.run(`ticket_title:${tid}`, `Live Title ${i}`)
      if (i <= 20) {
        // Two decisions for same trigger: latest (T-i) must win over earlier T-OLD
        insDec.run(`tr-dec-${i}`, 'T-OLD', baseAt + i)
        insDec.run(`tr-dec-${i}`, tid, baseAt + i + 1)
      }
      if (i > 20 && i <= 40) {
        // Input fallback (no decision row)
        insInput.run(tid, `tr-inp-${i}`, '{}')
      }
      if (i <= 10) {
        insProp.run(
          `prop-${i}`,
          i % 2 === 0 ? 'applied' : 'pending',
          baseAt,
          i % 2 === 0 ? baseAt + 100_000 : now + 60_000,
          i % 2 === 0 ? baseAt + 500 : null,
          i % 2 === 0 ? 'alice' : null,
        )
        insQ.run(
          `q-${i}`,
          tid,
          1,
          i % 2 === 0 ? 'answered' : 'pending',
          i % 2 === 0 ? JSON.stringify([{ questionId: 'q1', text: 'yes' }]) : null,
          i % 2 === 0 ? 'alice' : null,
          i % 2 === 0 ? baseAt + 600 : null,
          baseAt,
        )
      }
    }
    db.prepare(
      `INSERT INTO attention_snooze (target_kind, target_id, snoozed_until, snoozed_by, created_at)
       VALUES (2, 'q-1', ?, 'alice', ?)`,
    ).run(now + 60_000, baseAt)

    // Append 20 older main rows + 500 mixed/distinct/repeated rows (520 total so limit=500 has hasMore=true, remainingOlder=20).
    let ts = baseAt
    for (let i = 1; i <= 20; i++) {
      appendConversation(db, () => ++ts, {
        speaker: 'router',
        author: 'router',
        to: 'main',
        text: `older ${i}`,
      })
    }
    for (let i = 1; i <= 450; i++) {
      appendConversation(db, () => ++ts, {
        speaker: 'router',
        author: 'router',
        to: 'main',
        text: `task ${i}`,
        taskCard: {
          ticketId: `T-${i}`,
          title: `stale-${i}`,
          phase: 'working',
          event: 'ready',
          summary: `sum ${i}`,
        },
      })
    }
    // 20 person rows resolved via decision, 20 via input
    for (let i = 1; i <= 20; i++) {
      appendConversation(db, () => ++ts, {
        speaker: 'person',
        author: 'alice',
        to: 'main',
        triggerId: `tr-dec-${i}`,
        text: `dec msg ${i}`,
      })
    }
    for (let i = 21; i <= 40; i++) {
      appendConversation(db, () => ++ts, {
        speaker: 'person',
        author: 'alice',
        to: 'main',
        triggerId: `tr-inp-${i}`,
        text: `inp msg ${i}`,
      })
    }
    // 10 rows with repeated planCard, planNotice, deleted planCard, proposalCard, questionCard
    for (let i = 1; i <= 10; i++) {
      appendConversation(db, () => ++ts, {
        speaker: 'router',
        author: 'router',
        to: 'main',
        text: `mixed ${i}`,
        planCard: {
          planId: i === 10 ? 999 : (i % 2) + 1,
          slug: 'stale',
          title: 'stale',
          summary: 'stale',
          status: 'drafting',
          version: 1,
          stepCount: 0,
          roles: ['coder'],
        },
        planNotice: {
          planId: i === 10 ? 999 : 1,
          slug: 'stale',
          title: 'stale',
          status: 'drafting',
          noticeKind: 'milestone',
          summary: 'notice',
          completedTaskCount: 0,
          totalTaskCount: 0,
        },
        proposalCard: {
          proposalId: `prop-${((i - 1) % 5) + 1}`,
          domain: 'roles',
          action: 'save',
          riskLevel: 'L1',
          summary: 'prop',
          diff: { items: [] },
          status: 'pending',
          createdAt: baseAt,
          expiresAt: baseAt + 1000,
        },
        questionCard: {
          questionId: `q-${((i - 1) % 5) + 1}`,
          callerKind: 'role',
          targetKind: 'human',
          questions: [{ id: 'q1', prompt: 'Pick' }],
          status: 'pending',
          createdAt: baseAt,
        },
      })
    }
    db.exec('COMMIT')

    // Instrument db.prepare to count queries during readConversationPage(limit: 500)
    let queryCount = 0
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      queryCount++
      return origPrepare(sql)
    }) as typeof db.prepare

    let page: ReturnType<typeof readConversationPage>
    try {
      page = readConversationPage(db, { to: 'main', limit: 500, now })
    } finally {
      db.prepare = origPrepare
    }

    assert.equal(page.items.length, 500)
    assert.equal(page.hasMore, true)
    assert.equal(page.remainingOlder, 20)

    // Bounded query count: 2 pagination queries + ~12 batched hydration queries (including 2 chunks for 450 tickets/titles)
    assert.ok(
      queryCount <= 25,
      `expected bounded batch query count <= 25 for 500 hydrated rows, got ${queryCount}`,
    )

    // Verify hydrated values are accurate
    const t2Item = page.items.find((it) => it.taskCard?.ticketId === 'T-2')
    assert.equal(t2Item?.taskCard?.title, 'Live Title 2')
    assert.equal(t2Item?.taskCard?.planId, 1)
    assert.equal(t2Item?.taskCard?.planSlug, 'plan-one')
    assert.equal(t2Item?.taskCard?.needsPerson, true)

    const t450Item = page.items.find((it) => it.taskCard?.ticketId === 'T-450')
    assert.equal(t450Item?.taskCard?.title, 'Live Title 450')

    const decItem = page.items.find((it) => it.triggerId === 'tr-dec-1')
    assert.equal(decItem?.ticketId, 'T-1')

    const inpItem = page.items.find((it) => it.triggerId === 'tr-inp-25')
    assert.equal(inpItem?.ticketId, 'T-25')

    const mixed1 = page.items.find((it) => it.text === 'mixed 1')
    assert.equal(mixed1?.planCard?.slug, 'plan-two')
    assert.equal(mixed1?.planCard?.stepCount, 1)
    assert.equal(mixed1?.planNotice?.slug, 'plan-one')
    // Plan 1 has 3 execution tickets (T-1 ended, T-2/T-3 active); T-PLAN-1 is excluded.
    assert.equal(mixed1?.planNotice?.totalTaskCount, 3)
    assert.equal(mixed1?.planNotice?.completedTaskCount, 1)
    assert.equal(mixed1?.questionCard?.snoozedUntil, now + 60_000)

    const mixed2 = page.items.find((it) => it.text === 'mixed 2')
    assert.equal(mixed2?.proposalCard?.status, 'applied')
    assert.equal(mixed2?.proposalCard?.resolvedBy, 'alice')
    assert.equal(mixed2?.questionCard?.status, 'answered')
    assert.equal(mixed2?.questionCard?.answeredBy, 'alice')

    const mixed10 = page.items.find((it) => it.text === 'mixed 10')
    assert.equal(mixed10?.planCard?.deleted, true)
    assert.equal(mixed10?.planNotice?.deleted, true)

    // Verify child_report originMeta hydration in plan:<id> scope
    appendConversation(db, () => ++ts, {
      speaker: 'role',
      author: 'coder',
      role: 'coder',
      to: 'plan:1',
      ticketId: 'T-2',
      text: 'Finished step A',
    })
    const planPage = readConversationPage(db, { to: 'plan:1', limit: 10, now })
    const childReport = planPage.items.find((it) => it.text === 'Finished step A')
    assert.equal(childReport?.origin, 'child_report')
    assert.equal(childReport?.originMeta?.planId, 1)
    assert.equal(childReport?.originMeta?.planSlug, 'plan-one')
    assert.equal(childReport?.originMeta?.stepKey, 'step-a')
    assert.equal(childReport?.originMeta?.stepTitle, 'Step A')
  } finally {
    db.close()
  }
})

test('listUserFacingMainConversationTextsSince uses conversation_by_to index, strips $.images, and advances watermark incrementally', () => {
  const db = openStore(':memory:')
  try {
    const details = explainDetails(
      db,
      `SELECT id, json_remove(body, '$.images') AS body
         FROM conversation
        WHERE target_to = 'main' AND id > ? AND speaker != 'person'
        ORDER BY id ASC`,
      [0],
    )
    assert.equal(
      hasUnindexedTableScan(details, 'conversation'),
      false,
      `expected indexed SEARCH via conversation_by_to, got: ${details.join(' | ')}`,
    )
    assert.ok(
      details.some((d) => d.includes('conversation_by_to')),
      `expected conversation_by_to in EXPLAIN QUERY PLAN, got: ${details.join(' | ')}`,
    )

    const bigImage = 'I'.repeat(16 * 1024)
    insertConversationEntry(
      db,
      {
        speaker: 'person',
        to: 'main',
        text: 'human prompt',
        images: [{ data: bigImage }],
      } as never,
      1000,
    )
    insertConversationEntry(
      db,
      { speaker: 'router', to: 'main', text: 'first reply', images: [{ data: bigImage }] } as never,
      2000,
    )
    insertConversationEntry(
      db,
      {
        speaker: 'router',
        to: 'T-1',
        text: 'ticket scoped',
        images: [{ data: bigImage }],
      } as never,
      3000,
    )

    const seenSql: string[] = []
    const seenBodies: string[] = []
    const origPrepare = db.prepare.bind(db)
    ;(db as unknown as { prepare: typeof db.prepare }).prepare = ((sql: string) => {
      seenSql.push(sql)
      const stmt = origPrepare(sql)
      const origAll = stmt.all.bind(stmt)
      stmt.all = ((...args: unknown[]) => {
        const rows = origAll(...(args as [])) as { body?: string }[]
        if (/FROM\s+conversation\b/i.test(sql)) {
          for (const r of rows) {
            if (typeof r?.body === 'string') seenBodies.push(r.body)
          }
        }
        return rows
      }) as typeof stmt.all
      return stmt
    }) as typeof db.prepare

    try {
      const first = listUserFacingMainConversationTextsSince(db, 0)
      assert.deepEqual(first.texts, ['first reply'])
      assert.ok(first.lastId > 0)
      assert.ok(
        seenSql.some((s) => s.includes("json_remove(body, '$.images')")),
        'expected json_remove(body, $.images) in conversation query',
      )
      assert.equal(seenBodies.length, 1)
      assert.equal(seenBodies[0].includes(bigImage), false)

      const second = listUserFacingMainConversationTextsSince(db, first.lastId)
      assert.deepEqual(second, { lastId: first.lastId, texts: [] })
      assert.equal(seenBodies.length, 1)

      insertConversationEntry(
        db,
        {
          speaker: 'router',
          to: 'main',
          taskCard: { summary: 'card summary' },
          images: [{ data: bigImage }],
        } as never,
        4000,
      )
      const third = listUserFacingMainConversationTextsSince(db, second.lastId)
      assert.deepEqual(third.texts, ['card summary'])
      assert.ok(third.lastId > second.lastId)
      assert.equal(seenBodies.length, 2)
      assert.equal(seenBodies[1].includes(bigImage), false)
    } finally {
      db.prepare = origPrepare
    }
  } finally {
    db.close()
  }
})

test('metrics() works on a { readOnly: true } legacy DB without materialized conversation columns', () => {
  const dir = tempDir('legacy-metrics')
  const dbPath = join(dir, 'legacy-metrics.db')
  const seed = openStore(dbPath)
  try {
    seed.exec('DROP TABLE conversation')
    seed.exec(`CREATE TABLE conversation (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      body TEXT NOT NULL,
      at INTEGER NOT NULL
    )`)
    const bigImage = 'L'.repeat(16 * 1024)
    seed.prepare('INSERT INTO conversation (body, at) VALUES (?, ?), (?, ?)').run(
      JSON.stringify({ speaker: 'person', to: 'main', text: 'ignored human' }),
      1000,
      JSON.stringify({
        speaker: 'router',
        to: 'main',
        text: 'legacy assistant reply',
        images: [{ data: bigImage }],
      }),
      2000,
    )
  } finally {
    seed.close()
  }

  const ro = openStore(dbPath, { readOnly: true })
  try {
    const roCols = (ro.prepare('PRAGMA table_info(conversation)').all() as { name: string }[]).map(
      (c) => c.name,
    )
    assert.equal(roCols.includes('target_to'), false)

    const cold = metrics({ db: ro, now: () => 3000 })
    const warm = metrics({ db: ro, now: () => 3000 })
    assert.deepEqual(warm, cold)
    assert.equal(cold.attention.deliveredMessages, 1)
    assert.equal(cold.attention.humanReadChars, 'legacy assistant reply'.length)
  } finally {
    ro.close()
  }
})

test('listProposalActorsByIds selects only id and actor without parsing JSON blobs', () => {
  const db = openStore(':memory:')
  try {
    const now = 1_700_000_000_000
    insertProposal(db, {
      id: 'prop-actor-1',
      triggerId: 'tr-1',
      actor: 'bob',
      domain: 'roles',
      action: 'save',
      riskLevel: 'L1',
      summary: 'bob proposal',
      diff: { items: [] },
      payload: { key: 'value' },
      createdAt: now,
      expiresAt: now + 60_000,
    })
    // Corrupt JSON columns on a second row to prove listProposalActorsByIds does not read/parse them.
    db.prepare(
      `INSERT INTO control_proposal (
        id, trigger_id, actor, domain, action, risk_level, summary,
        diff_json, payload_json, status, result_json, created_at, expires_at
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'applied', ?, ?, ?)`,
    ).run(
      'prop-actor-2',
      'tr-2',
      'alice',
      'roles',
      'save',
      'L1',
      'alice proposal',
      '{not-valid-json',
      '{not-valid-json',
      '{not-valid-json',
      now,
      now + 60_000,
    )

    const seenSql: string[] = []
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      seenSql.push(sql)
      return origPrepare(sql)
    }) as typeof db.prepare

    try {
      assert.equal(listProposalActorsByIds(db, []).size, 0)
      assert.equal(seenSql.length, 0)

      const actors = listProposalActorsByIds(db, [
        'prop-actor-1',
        'prop-actor-2',
        'prop-missing',
        'prop-actor-1',
      ])
      assert.equal(actors.size, 2)
      assert.equal(actors.get('prop-actor-1'), 'bob')
      assert.equal(actors.get('prop-actor-2'), 'alice')
      assert.equal(actors.has('prop-missing'), false)
      assert.equal(seenSql.length, 1)
      assert.match(seenSql[0], /SELECT id, actor FROM control_proposal WHERE id IN \(/i)
      assert.equal(seenSql[0].includes('diff_json'), false)
      assert.equal(seenSql[0].includes('payload_json'), false)
      assert.equal(seenSql[0].includes('result_json'), false)
    } finally {
      db.prepare = origPrepare
    }
  } finally {
    db.close()
  }
})

test('readConversationPage with ownerLogin batch-prefetches entity owners across all 5 tables with bounded SQLite statements', () => {
  const db = openStore(':memory:')
  try {
    const now = 1_700_000_000_000
    const perTable = 50 // 250 unique entities across ticket, plan, trigger, control_proposal, user_question
    const expectedOwnedIds: number[] = []

    db.exec('BEGIN')
    const insTicket = db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    )
    const insPlan = db.prepare(
      `INSERT INTO plan (id, slug, title, body_markdown, status, version, initiator, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    )
    const insTrigger = db.prepare(
      `INSERT INTO trigger (id, thread_id, data, disposition, received_at)
       VALUES (?, ?, ?, ?, ?)`,
    )
    const insQuestion = db.prepare(
      `INSERT INTO user_question (id, caller_kind, target_kind, initiator, questions_json, status, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    )

    for (let i = 1; i <= perTable; i++) {
      const owner = i % 2 === 0 ? 'bob' : 'alice'
      const ticketId = `T-OWN-${i}`
      insTicket.run(
        ticketId,
        `t-own-${i}`,
        `gui:${owner}`,
        JSON.stringify({ title: `Ticket ${i}` }),
        '[]',
        JSON.stringify({ initiator: owner }),
        now + i,
      )
      insPlan.run(i, `plan-own-${i}`, `Plan ${i}`, `# Plan ${i}`, 0, 1, owner, now + i, now + i)
      insTrigger.run(
        `tr-own-${i}`,
        'gui:main',
        JSON.stringify({ id: `tr-own-${i}`, actor: { login: owner } }),
        'accepted',
        now + i,
      )
      insertProposal(db, {
        id: `prop-own-${i}`,
        triggerId: `tr-own-${i}`,
        actor: owner,
        domain: 'roles',
        action: 'save',
        riskLevel: 'L1',
        summary: `Proposal ${i}`,
        diff: { items: [] },
        payload: {},
        createdAt: now + i,
        expiresAt: now + 600_000,
      })
      insQuestion.run(
        `q-own-${i}`,
        'role',
        'human',
        owner,
        JSON.stringify([{ id: 'q1', prompt: 'Pick' }]),
        'pending',
        now + i,
      )

      const id1 = appendConversation(db, () => now + i * 10 + 1, {
        speaker: 'role',
        author: 'coder',
        text: `ticket msg ${i}`,
        to: 'main',
        ticketId,
      })!
      const id2 = appendConversation(db, () => now + i * 10 + 2, {
        speaker: 'router',
        author: 'router',
        text: `plan notice ${i}`,
        to: 'main',
        planNotice: {
          planId: i,
          slug: `plan-own-${i}`,
          title: `Plan ${i}`,
          status: 'drafting',
          noticeKind: 'info',
          summary: `Plan ${i}`,
          completedTaskCount: 0,
          totalTaskCount: 0,
        },
      })!
      const id3 = appendConversation(db, () => now + i * 10 + 3, {
        speaker: 'router',
        author: 'router',
        text: `trigger msg ${i}`,
        to: 'main',
        triggerId: `tr-own-${i}`,
      })!
      const id4 = appendConversation(db, () => now + i * 10 + 4, {
        speaker: 'router',
        author: 'router',
        text: `proposal msg ${i}`,
        to: 'main',
        proposalCard: {
          proposalId: `prop-own-${i}`,
          domain: 'roles',
          action: 'save',
          riskLevel: 'L1',
          summary: `Proposal ${i}`,
          diff: { items: [] },
          status: 'pending',
          createdAt: now + i,
          expiresAt: now + 600_000,
        },
      })!
      const id5 = appendConversation(db, () => now + i * 10 + 5, {
        speaker: 'router',
        author: 'router',
        text: `question msg ${i}`,
        to: 'main',
        questionCard: {
          questionId: `q-own-${i}`,
          callerKind: 'role',
          targetKind: 'human',
          questions: [{ id: 'q1', prompt: 'Pick' }],
          status: 'pending',
          createdAt: now + i,
        },
      })!
      if (owner === 'bob') {
        expectedOwnedIds.push(id1, id2, id3, id4, id5)
      }
    }

    // Edge cases: missing IDs (negative cache), mixed-ownership aggregated cards (fail-closed),
    // all-owned aggregated cards, ticket-over-plan precedence, and originMeta.
    appendConversation(db, () => now + 10_001, {
      speaker: 'role',
      author: 'coder',
      text: 'missing ticket 1',
      to: 'main',
      ticketId: 'T-MISSING-CACHE',
    })
    appendConversation(db, () => now + 10_002, {
      speaker: 'role',
      author: 'coder',
      text: 'missing ticket 2',
      to: 'main',
      ticketId: 'T-MISSING-CACHE',
    })
    // Mixed-ownership taskCards (bob's T-OWN-2 + alice's T-OWN-1) -> must fail closed.
    appendConversation(db, () => now + 10_003, {
      speaker: 'router',
      author: 'router',
      text: 'mixed task cards',
      to: 'main',
      taskCards: [
        {
          ticketId: 'T-OWN-2',
          title: 'Bob',
          phase: 'working',
          event: 'dispatched',
          summary: 'bob',
        },
        {
          ticketId: 'T-OWN-1',
          title: 'Alice',
          phase: 'working',
          event: 'dispatched',
          summary: 'alice',
        },
      ],
    })
    // Ticket-over-plan precedence: alice's ticket inside bob's plan -> must fail closed.
    appendConversation(db, () => now + 10_004, {
      speaker: 'router',
      author: 'router',
      text: 'ticket over plan leak',
      to: 'main',
      taskCard: {
        ticketId: 'T-OWN-1',
        planId: 2,
        title: 'Alice ticket on Bob plan',
        phase: 'working',
        event: 'dispatched',
        summary: 'leak',
      },
    })
    // All-owned aggregated cards (bob's T-OWN-2, T-OWN-4, prop-own-2) -> must be visible.
    const allOwnedAggId = appendConversation(db, () => now + 10_005, {
      speaker: 'router',
      author: 'router',
      text: 'all owned aggregated',
      to: 'main',
      taskCards: [
        {
          ticketId: 'T-OWN-2',
          title: 'Bob 2',
          phase: 'working',
          event: 'dispatched',
          summary: 'bob 2',
        },
        {
          ticketId: 'T-OWN-4',
          title: 'Bob 4',
          phase: 'working',
          event: 'dispatched',
          summary: 'bob 4',
        },
      ],
      proposalCards: [
        {
          proposalId: 'prop-own-2',
          domain: 'roles',
          action: 'save',
          riskLevel: 'L1',
          summary: 'bob prop',
          diff: { items: [] },
          status: 'pending',
          createdAt: now,
          expiresAt: now + 600_000,
        },
      ],
    })!
    expectedOwnedIds.push(allOwnedAggId)

    // originMeta-only ownership (bob's originPlanId = 2) -> must be visible.
    const originOwnedId = appendConversation(db, () => now + 10_006, {
      speaker: 'router',
      author: 'router',
      text: 'origin plan owned',
      to: 'main',
      origin: 'child_report',
      originMeta: { planId: 2, summary: 'bob plan report' },
    })!
    expectedOwnedIds.push(originOwnedId)
    db.exec('COMMIT')

    // Instrument db.prepare to count queries and verify no full-row ownership lookups occur.
    const seenSql: string[] = []
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      seenSql.push(sql)
      return origPrepare(sql)
    }) as typeof db.prepare

    let page: ReturnType<typeof readConversationPage>
    try {
      page = readConversationPage(db, { to: 'main', limit: 50, ownerLogin: 'bob', now })
    } finally {
      db.prepare = origPrepare
    }

    assert.equal(page.items.length, 50)
    assert.equal(page.hasMore, true)
    assert.equal(page.remainingOlder, expectedOwnedIds.length - 50)
    assert.deepEqual(
      page.items.map((it) => it.id),
      expectedOwnedIds.slice(-50),
    )
    assert.ok(
      seenSql.length <= 40,
      `expected bounded batch query count <= 40 for 250+ unique entities, got ${seenSql.length}`,
    )
    assert.equal(
      seenSql.some((s) => /SELECT \* FROM (plan|control_proposal|trigger)\b/i.test(s)),
      false,
      'ownership checks must not execute SELECT * on plan, control_proposal, or trigger',
    )

    // Forward scan (`after > 0`) should also use bounded batch queries and return exact owned IDs.
    const forwardSql: string[] = []
    db.prepare = ((sql: string) => {
      forwardSql.push(sql)
      return origPrepare(sql)
    }) as typeof db.prepare
    let forwardPage: ReturnType<typeof readConversationPage>
    try {
      forwardPage = readConversationPage(db, {
        to: 'main',
        after: expectedOwnedIds[49],
        limit: 50,
        ownerLogin: 'bob',
        now,
      })
    } finally {
      db.prepare = origPrepare
    }
    assert.equal(forwardPage.items.length, 50)
    assert.equal(forwardPage.hasMore, true)
    assert.equal(forwardPage.remainingOlder, 0)
    assert.deepEqual(
      forwardPage.items.map((it) => it.id),
      expectedOwnedIds.slice(50, 100),
    )
    assert.ok(
      forwardSql.length <= 35,
      `expected bounded forward-scan query count <= 35, got ${forwardSql.length}`,
    )

    // Single-item lookup should also avoid SELECT * on plan/control_proposal/trigger.
    const singleSql: string[] = []
    db.prepare = ((sql: string) => {
      singleSql.push(sql)
      return origPrepare(sql)
    }) as typeof db.prepare
    try {
      const ownedItem = conversationItemByIdForOwner(db, allOwnedAggId, 'bob')
      assert.equal(ownedItem?.id, allOwnedAggId)
      const deniedItem = conversationItemByIdForOwner(db, allOwnedAggId, 'alice')
      assert.equal(deniedItem, undefined)
    } finally {
      db.prepare = origPrepare
    }
    assert.equal(
      singleSql.some((s) => /SELECT \* FROM (plan|control_proposal|trigger)\b/i.test(s)),
      false,
      'conversationItemByIdForOwner must not execute SELECT * on plan, control_proposal, or trigger',
    )
  } finally {
    db.close()
  }
})

test('trigger actor login helpers and owner prefetch handle malformed trigger JSON without throwing', () => {
  const db = openStore(':memory:')
  try {
    const now = 1_700_000_000_000
    const insTrigger = db.prepare(
      `INSERT INTO trigger (id, thread_id, data, disposition, received_at)
       VALUES (?, 'gui:main', ?, 'accepted', ?)`,
    )
    insTrigger.run('tr-valid-bob', JSON.stringify({ actor: { login: 'bob' } }), now)
    insTrigger.run('tr-malformed', '{not-valid-json', now + 1)
    insTrigger.run('tr-non-string', JSON.stringify({ actor: { login: 12345 } }), now + 2)

    assert.equal(getTriggerActorLogin(db, 'tr-valid-bob'), 'bob')
    assert.equal(getTriggerActorLogin(db, 'tr-malformed'), undefined)
    assert.equal(getTriggerActorLogin(db, 'tr-non-string'), undefined)

    const logins = listTriggerActorLoginsByIds(db, [
      'tr-valid-bob',
      'tr-malformed',
      'tr-non-string',
      'tr-missing',
    ])
    assert.equal(logins.size, 1)
    assert.equal(logins.get('tr-valid-bob'), 'bob')
    assert.equal(logins.has('tr-malformed'), false)
    assert.equal(logins.has('tr-non-string'), false)

    const validId = appendConversation(db, () => now + 10, {
      speaker: 'router',
      author: 'router',
      text: 'valid trigger msg',
      to: 'main',
      triggerId: 'tr-valid-bob',
    })!
    appendConversation(db, () => now + 11, {
      speaker: 'router',
      author: 'router',
      text: 'malformed trigger msg',
      to: 'main',
      triggerId: 'tr-malformed',
    })

    const page = readConversationPage(db, { to: 'main', limit: 20, ownerLogin: 'bob', now })
    assert.deepEqual(
      page.items.map((it) => it.id),
      [validId],
    )
  } finally {
    db.close()
  }
})

test('owner prefetch chunks >400 unique IDs per batch cleanly across listProposalActorsByIds and readConversationPage', () => {
  const db = openStore(':memory:')
  try {
    const now = 1_700_000_000_000
    const totalIds = 450

    db.exec('BEGIN')
    const insTicket = db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    )
    for (let i = 1; i <= totalIds; i++) {
      // Put an alice-owned entity in the >400 tail (id 449) to verify tail chunk authorization.
      const owner = i === 449 ? 'alice' : 'bob'
      insTicket.run(
        `T-CHUNK-${i}`,
        `t-chunk-${i}`,
        `gui:${owner}`,
        JSON.stringify({ title: `Ticket ${i}` }),
        '[]',
        JSON.stringify({ initiator: owner }),
        now + i,
      )
      insertProposal(db, {
        id: `prop-chunk-${i}`,
        triggerId: `tr-chunk-${i}`,
        actor: owner,
        domain: 'roles',
        action: 'save',
        riskLevel: 'L1',
        summary: `Proposal ${i}`,
        diff: { items: [] },
        payload: {},
        createdAt: now + i,
        expiresAt: now + 600_000,
      })
    }

    // 10 conversation rows in a single owner-scan batch, each carrying 45 unique taskCards + 45 unique proposalCards (450 total each).
    const expectedOwnedIds: number[] = []
    for (let rowIdx = 0; rowIdx < 10; rowIdx++) {
      const start = rowIdx * 45 + 1
      const end = start + 44
      const taskCards = []
      const proposalCards = []
      for (let i = start; i <= end; i++) {
        taskCards.push({
          ticketId: `T-CHUNK-${i}`,
          title: `Ticket ${i}`,
          phase: 'working',
          event: 'dispatched' as const,
          summary: `summary ${i}`,
        })
        proposalCards.push({
          proposalId: `prop-chunk-${i}`,
          domain: 'roles',
          action: 'save',
          riskLevel: 'L1' as const,
          summary: `Proposal ${i}`,
          diff: { items: [] },
          status: 'pending' as const,
          createdAt: now + i,
          expiresAt: now + 600_000,
        })
      }
      const id = appendConversation(db, () => now + 10_000 + rowIdx, {
        speaker: 'router',
        author: 'router',
        text: `chunk row ${rowIdx}`,
        to: 'main',
        taskCards,
        proposalCards,
      })!
      // Row 9 contains entity 449 (alice) in the >400 tail -> must fail closed.
      if (rowIdx !== 9) {
        expectedOwnedIds.push(id)
      }
    }
    db.exec('COMMIT')

    // 1. Direct unit check on listProposalActorsByIds with 450 IDs (400 + 50 chunks).
    const propChunkCounts: number[] = []
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      const stmt = origPrepare(sql)
      if (/SELECT id, actor FROM control_proposal WHERE id IN \(/i.test(sql)) {
        const origAll = stmt.all.bind(stmt)
        stmt.all = ((...args: unknown[]) => {
          propChunkCounts.push(args.length)
          return origAll(...(args as []))
        }) as typeof stmt.all
      }
      return stmt
    }) as typeof db.prepare

    try {
      const allIds = Array.from({ length: totalIds }, (_, i) => `prop-chunk-${i + 1}`)
      const actors = listProposalActorsByIds(db, allIds)
      assert.equal(actors.size, totalIds)
      assert.equal(actors.get('prop-chunk-1'), 'bob')
      assert.equal(actors.get('prop-chunk-449'), 'alice')
      assert.equal(actors.get('prop-chunk-450'), 'bob')
    } finally {
      db.prepare = origPrepare
    }
    assert.deepEqual(propChunkCounts, [400, 50])

    // 2. End-to-end readConversationPage with >400 unique tickets & proposals in a single scan batch.
    const ticketPrefetchChunks: number[] = []
    const proposalPrefetchChunks: number[] = []
    db.prepare = ((sql: string) => {
      const stmt = origPrepare(sql)
      const isTicketOwner =
        /FROM ticket WHERE id IN \(/i.test(sql) &&
        /placement/i.test(sql) &&
        !/short_name/i.test(sql)
      const isPropActor = /SELECT id, actor FROM control_proposal WHERE id IN \(/i.test(sql)
      if (isTicketOwner || isPropActor) {
        const origAll = stmt.all.bind(stmt)
        stmt.all = ((...args: unknown[]) => {
          if (isTicketOwner) ticketPrefetchChunks.push(args.length)
          if (isPropActor) proposalPrefetchChunks.push(args.length)
          return origAll(...(args as []))
        }) as typeof stmt.all
      }
      return stmt
    }) as typeof db.prepare

    let page: ReturnType<typeof readConversationPage>
    try {
      page = readConversationPage(db, { to: 'main', limit: 20, ownerLogin: 'bob', now })
    } finally {
      db.prepare = origPrepare
    }

    assert.deepEqual(ticketPrefetchChunks, [400, 50])
    assert.deepEqual(proposalPrefetchChunks, [400, 50])
    assert.equal(page.items.length, 9)
    assert.deepEqual(
      page.items.map((it) => it.id),
      expectedOwnedIds,
    )
  } finally {
    db.close()
  }
})

test('readConversationPage negative-caches missing entity IDs across multiple scan batches and remainingOlder', () => {
  const db = openStore(':memory:')
  try {
    const now = 1_700_000_000_000
    const missingTicket = 'T-MISSING-CROSS-BATCH'
    const missingPlan = 999_999
    const missingTrigger = 'tr-missing-cross-batch'
    const missingProposal = 'prop-missing-cross-batch'
    const missingQuestion = 'q-missing-cross-batch'

    db.exec('BEGIN')
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES ('T-BOB-CROSS', 't-bob-cross', 'gui:bob', '{"title":"Bob"}', '[]', '{"initiator":"bob"}', ?),
              ('T-ALICE-CROSS', 't-alice-cross', 'gui:alice', '{"title":"Alice"}', '[]', '{"initiator":"alice"}', ?)`,
    ).run(now, now)

    // With limit=20, owner scan batchSize is max(64, 20*2) = 64.
    // Seed 4 batches of 64 rows each (256 rows total):
    // - Each batch repeats all 5 missing IDs plus alice-owned filler rows and 8 bob-owned rows (32 bob rows total).
    // - Backward scan needs 3 batches to collect 20 bob rows + hasMore, and remainingOlder scans the remaining batch(es).
    const expectedOwnedIds: number[] = []
    let ts = now
    for (let batchIdx = 0; batchIdx < 4; batchIdx++) {
      appendConversation(db, () => ++ts, {
        speaker: 'role',
        author: 'coder',
        text: `missing ticket b${batchIdx}`,
        to: 'main',
        ticketId: missingTicket,
      })
      appendConversation(db, () => ++ts, {
        speaker: 'router',
        author: 'router',
        text: `missing plan b${batchIdx}`,
        to: 'main',
        planNotice: {
          planId: missingPlan,
          slug: 'missing',
          title: 'Missing',
          status: 'drafting',
          noticeKind: 'info',
          summary: 'missing',
          completedTaskCount: 0,
          totalTaskCount: 0,
        },
      })
      appendConversation(db, () => ++ts, {
        speaker: 'router',
        author: 'router',
        text: `missing trigger b${batchIdx}`,
        to: 'main',
        triggerId: missingTrigger,
      })
      appendConversation(db, () => ++ts, {
        speaker: 'router',
        author: 'router',
        text: `missing proposal b${batchIdx}`,
        to: 'main',
        proposalCard: {
          proposalId: missingProposal,
          domain: 'roles',
          action: 'save',
          riskLevel: 'L1',
          summary: 'missing',
          diff: { items: [] },
          status: 'pending',
          createdAt: now,
          expiresAt: now + 600_000,
        },
      })
      appendConversation(db, () => ++ts, {
        speaker: 'router',
        author: 'router',
        text: `missing question b${batchIdx}`,
        to: 'main',
        questionCard: {
          questionId: missingQuestion,
          callerKind: 'role',
          targetKind: 'human',
          questions: [{ id: 'q1', prompt: 'Pick' }],
          status: 'pending',
          createdAt: now,
        },
      })
      for (let j = 0; j < 8; j++) {
        const id = appendConversation(db, () => ++ts, {
          speaker: 'role',
          author: 'coder',
          text: `bob b${batchIdx}-${j}`,
          to: 'main',
          ticketId: 'T-BOB-CROSS',
        })!
        expectedOwnedIds.push(id)
      }
      for (let j = 0; j < 51; j++) {
        appendConversation(db, () => ++ts, {
          speaker: 'role',
          author: 'coder',
          text: `alice b${batchIdx}-${j}`,
          to: 'main',
          ticketId: 'T-ALICE-CROSS',
        })
      }
    }
    db.exec('COMMIT')

    const queriedMissingCounts = new Map<string | number, number>([
      [missingTicket, 0],
      [missingPlan, 0],
      [missingTrigger, 0],
      [missingProposal, 0],
      [missingQuestion, 0],
    ])
    let ownerScanBatches = 0

    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      const stmt = origPrepare(sql)
      const isScanBatch =
        /FROM conversation WHERE\b/i.test(sql) && /ORDER BY id DESC LIMIT/i.test(sql)
      const isOwnerLookup =
        /FROM (ticket|plan|trigger|control_proposal|user_question) WHERE id IN \(/i.test(sql)
      if (isScanBatch || isOwnerLookup) {
        const origAll = stmt.all.bind(stmt)
        stmt.all = ((...args: unknown[]) => {
          if (isScanBatch) ownerScanBatches++
          if (isOwnerLookup) {
            for (const arg of args) {
              if (
                (typeof arg === 'string' || typeof arg === 'number') &&
                queriedMissingCounts.has(arg)
              ) {
                queriedMissingCounts.set(arg, (queriedMissingCounts.get(arg) ?? 0) + 1)
              }
            }
          }
          return origAll(...(args as []))
        }) as typeof stmt.all
      }
      return stmt
    }) as typeof db.prepare

    let page: ReturnType<typeof readConversationPage>
    try {
      page = readConversationPage(db, { to: 'main', limit: 20, ownerLogin: 'bob', now })
    } finally {
      db.prepare = origPrepare
    }

    assert.equal(page.items.length, 20)
    assert.equal(page.hasMore, true)
    assert.equal(page.remainingOlder, expectedOwnedIds.length - 20)
    assert.deepEqual(
      page.items.map((it) => it.id),
      expectedOwnedIds.slice(-20),
    )
    assert.ok(
      ownerScanBatches >= 4,
      `expected >= 4 owner scan batches (3 page-fill + remainingOlder), got ${ownerScanBatches}`,
    )
    for (const [missingId, count] of queriedMissingCounts) {
      assert.equal(
        count,
        1,
        `expected missing ID ${String(missingId)} to be queried exactly once across all batches, got ${count}`,
      )
    }
  } finally {
    db.close()
  }
})

test('EXPLAIN QUERY PLAN uses decision_actor_text_ticket and input_author_text_ticket for batched fallback lookups', () => {
  const db = openStore(':memory:')
  try {
    const baseAt = 1_700_000_000_000
    db.exec('BEGIN')
    const insDec = db.prepare(
      `INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, note, ticket_id, policy_version, candidate, at)
       VALUES (?, 'gui:main', 'explicit', 'main_session', 'accept', NULL, ?, 'v1', ?, ?)`,
    )
    const insInput = db.prepare(
      'INSERT INTO input (ticket_id, trigger_id, item, assignment_id) VALUES (?, ?, ?, NULL)',
    )
    for (let i = 1; i <= 50; i++) {
      insDec.run(
        `tr-d-${i}`,
        `T-D-${i}`,
        JSON.stringify({ actor: 'alice', text: `dec-${i}` }),
        baseAt + i,
      )
      insInput.run(`T-I-${i}`, `tr-i-${i}`, JSON.stringify({ author: 'alice', text: `inp-${i}` }))
    }
    db.exec('COMMIT')

    const decisionBatchSql = `WITH pairs(author, text) AS (VALUES (?, ?), (?, ?))
       SELECT pairs.author,
              pairs.text,
              (
                SELECT decision.ticket_id
                  FROM decision
                 WHERE decision.ticket_id IS NOT NULL
                   AND json_extract(decision.candidate, '$.actor') = pairs.author
                   AND json_extract(decision.candidate, '$.text') = pairs.text
                 ORDER BY decision.id DESC
                 LIMIT 1
              ) AS ticket_id
         FROM pairs`

    const inputBatchSql = `WITH pairs(author, text) AS (VALUES (?, ?), (?, ?))
       SELECT pairs.author,
              pairs.text,
              (
                SELECT input.ticket_id
                  FROM input
                 WHERE json_extract(input.item, '$.author') = pairs.author
                   AND json_extract(input.item, '$.text') = pairs.text
                 ORDER BY input.id DESC
                 LIMIT 1
              ) AS ticket_id
         FROM pairs`

    const assertIndexedPlans = (phase: string) => {
      const decisionBatchPlan = explainDetails(db, decisionBatchSql, [
        'alice',
        'dec-1',
        'alice',
        'dec-2',
      ])
      assert.equal(
        hasUnindexedTableScan(decisionBatchPlan, 'decision'),
        false,
        `${phase}: ${decisionBatchPlan.join(' | ')}`,
      )
      assert.ok(
        decisionBatchPlan.some((d) =>
          d.includes('SEARCH decision USING INDEX decision_actor_text_ticket'),
        ),
        `${phase}: expected SEARCH decision USING INDEX decision_actor_text_ticket, got: ${decisionBatchPlan.join(' | ')}`,
      )
      assert.equal(
        decisionBatchPlan.some((d) => d.includes('USE TEMP B-TREE')),
        false,
        `${phase}: ${decisionBatchPlan.join(' | ')}`,
      )

      const inputBatchPlan = explainDetails(db, inputBatchSql, ['alice', 'inp-1', 'alice', 'inp-2'])
      assert.equal(
        hasUnindexedTableScan(inputBatchPlan, 'input'),
        false,
        `${phase}: ${inputBatchPlan.join(' | ')}`,
      )
      assert.ok(
        inputBatchPlan.some((d) => d.includes('SEARCH input USING INDEX input_author_text_ticket')),
        `${phase}: expected SEARCH input USING INDEX input_author_text_ticket, got: ${inputBatchPlan.join(' | ')}`,
      )
      assert.equal(
        inputBatchPlan.some((d) => d.includes('USE TEMP B-TREE')),
        false,
        `${phase}: ${inputBatchPlan.join(' | ')}`,
      )
    }

    assertIndexedPlans('before ANALYZE')
    db.exec('ANALYZE')
    assertIndexedPlans('after ANALYZE')
  } finally {
    db.close()
  }
})

test('hydrateConversationRows resolves unlinked person messages with decision-over-input precedence, newest id wins, duplicate pairs, >200 chunking, and readOnly fallback', () => {
  const dir = tempDir('sa-conv-actor-text-batch-')
  const dbPath = join(dir, 'hub.db')
  const db = openStore(dbPath)
  const baseAt = 1_700_000_000_000
  let ts = baseAt

  try {
    db.exec('BEGIN')
    const insDec = db.prepare(
      `INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, note, ticket_id, policy_version, candidate, at)
       VALUES (?, 'gui:main', 'explicit', 'main_session', 'accept', NULL, ?, 'v1', ?, ?)`,
    )
    const insInput = db.prepare(
      'INSERT INTO input (ticket_id, trigger_id, item, assignment_id) VALUES (?, ?, ?, NULL)',
    )

    // Case 1: decision has older ticket, newer ticket, and an even newer NULL ticket_id row, plus an input row.
    // Must resolve the newest non-null decision.ticket_id (T-DEC-NEW), beating input (T-INP-SHOULD-LOSE).
    insDec.run(
      'tr-1a',
      'T-DEC-OLD',
      JSON.stringify({ actor: 'alice', text: 'shared prompt' }),
      baseAt + 1,
    )
    insDec.run(
      'tr-1b',
      'T-DEC-NEW',
      JSON.stringify({ actor: 'alice', text: 'shared prompt' }),
      baseAt + 2,
    )
    insDec.run('tr-1c', null, JSON.stringify({ actor: 'alice', text: 'shared prompt' }), baseAt + 3)
    insInput.run(
      'T-INP-SHOULD-LOSE',
      'tr-1d',
      JSON.stringify({ author: 'alice', text: 'shared prompt' }),
    )

    // Case 2: only input matches (multiple rows); highest input.id (T-INP-NEW) must win.
    insInput.run('T-INP-OLD', 'tr-2a', JSON.stringify({ author: 'bob', text: 'input only' }))
    insInput.run('T-INP-NEW', 'tr-2b', JSON.stringify({ author: 'bob', text: 'input only' }))

    // Case 3: >200 unique pairs across chunks (230 total: 115 resolved by decision, 115 by input).
    for (let i = 1; i <= 230; i++) {
      if (i % 2 === 1) {
        insDec.run(
          `tr-chunk-d-${i}`,
          `T-CHUNK-D-${i}`,
          JSON.stringify({ actor: 'carol', text: `chunk-msg-${i}` }),
          baseAt + 100 + i,
        )
      } else {
        insInput.run(
          `T-CHUNK-I-${i}`,
          `tr-chunk-i-${i}`,
          JSON.stringify({ author: 'carol', text: `chunk-msg-${i}` }),
        )
      }
    }

    // Append duplicate (author, text) rows + unmatched row + 230 distinct rows (>200 chunk boundary).
    appendConversation(db, () => ++ts, {
      speaker: 'person',
      author: 'alice',
      to: 'main',
      text: 'shared prompt',
    })
    appendConversation(db, () => ++ts, {
      speaker: 'person',
      author: 'alice',
      to: 'main',
      text: 'shared prompt',
    })
    appendConversation(db, () => ++ts, {
      speaker: 'person',
      author: 'bob',
      to: 'main',
      text: 'input only',
    })
    appendConversation(db, () => ++ts, {
      speaker: 'person',
      author: 'bob',
      to: 'main',
      text: 'input only',
    })
    appendConversation(db, () => ++ts, {
      speaker: 'person',
      author: 'dave',
      to: 'main',
      text: 'no match anywhere',
    })
    for (let i = 1; i <= 230; i++) {
      appendConversation(db, () => ++ts, {
        speaker: 'person',
        author: 'carol',
        to: 'main',
        text: `chunk-msg-${i}`,
      })
    }
    db.exec('COMMIT')

    const verifyPage = (conn: Db) => {
      const page = readConversationPage(conn, { to: 'main', limit: 300 })
      assert.equal(page.items.length, 235)
      const sharedItems = page.items.filter(
        (it) => it.author === 'alice' && it.text === 'shared prompt',
      )
      assert.equal(sharedItems.length, 2)
      for (const it of sharedItems) {
        assert.equal(it.ticketId, 'T-DEC-NEW')
      }
      const inputItems = page.items.filter((it) => it.author === 'bob' && it.text === 'input only')
      assert.equal(inputItems.length, 2)
      for (const it of inputItems) {
        assert.equal(it.ticketId, 'T-INP-NEW')
      }
      const unmatched = page.items.find((it) => it.author === 'dave')
      assert.equal(unmatched?.ticketId, undefined)
      for (let i = 1; i <= 230; i++) {
        const expected = i % 2 === 1 ? `T-CHUNK-D-${i}` : `T-CHUNK-I-${i}`
        const item = page.items.find((it) => it.author === 'carol' && it.text === `chunk-msg-${i}`)
        assert.equal(item?.ticketId, expected, `mismatch for chunk-msg-${i}`)
      }
    }

    verifyPage(db)

    // Drop the new expression indexes to simulate an older DB snapshot opened readOnly: true.
    db.exec('DROP INDEX decision_actor_text_ticket')
    db.exec('DROP INDEX input_author_text_ticket')
  } finally {
    db.close()
  }

  const ro = openStore(dbPath, { readOnly: true })
  try {
    const roIndexes = new Set(
      (
        ro.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
          name: string
        }[]
      ).map((r) => r.name),
    )
    assert.equal(roIndexes.has('decision_actor_text_ticket'), false)
    assert.equal(roIndexes.has('input_author_text_ticket'), false)

    const page = readConversationPage(ro, { to: 'main', limit: 300 })
    assert.equal(page.items.length, 235)
    assert.equal(
      page.items.find((it) => it.author === 'alice' && it.text === 'shared prompt')?.ticketId,
      'T-DEC-NEW',
    )
    assert.equal(
      page.items.find((it) => it.author === 'bob' && it.text === 'input only')?.ticketId,
      'T-INP-NEW',
    )
    assert.equal(
      page.items.find((it) => it.author === 'carol' && it.text === 'chunk-msg-230')?.ticketId,
      'T-CHUNK-I-230',
    )
  } finally {
    ro.close()
  }

  // Re-opening writable automatically recreates both expression indexes.
  const upgraded = openStore(dbPath)
  try {
    const upgradedIndexes = new Set(
      (
        upgraded.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
          name: string
        }[]
      ).map((r) => r.name),
    )
    assert.ok(upgradedIndexes.has('decision_actor_text_ticket'))
    assert.ok(upgradedIndexes.has('input_author_text_ticket'))
  } finally {
    upgraded.close()
  }
})

test('hydrateConversationRows executes <= 5 SQLite queries on a 200-message unlinked person page', () => {
  const db = openStore(':memory:')
  try {
    const baseAt = 1_700_000_000_000
    let ts = baseAt
    db.exec('BEGIN')
    const insDec = db.prepare(
      `INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, note, ticket_id, policy_version, candidate, at)
       VALUES (?, 'gui:main', 'explicit', 'main_session', 'accept', NULL, ?, 'v1', ?, ?)`,
    )
    const insInput = db.prepare(
      'INSERT INTO input (ticket_id, trigger_id, item, assignment_id) VALUES (?, ?, ?, NULL)',
    )
    for (let i = 1; i <= 200; i++) {
      if (i % 3 === 0) {
        insDec.run(
          `tr-u-d-${i}`,
          `T-U-D-${i}`,
          JSON.stringify({ actor: 'alice', text: `unlinked-${i}` }),
          baseAt + i,
        )
      } else if (i % 3 === 1) {
        insInput.run(
          `T-U-I-${i}`,
          `tr-u-i-${i}`,
          JSON.stringify({ author: 'alice', text: `unlinked-${i}` }),
        )
      }
      appendConversation(db, () => ++ts, {
        speaker: 'person',
        author: 'alice',
        to: 'main',
        text: `unlinked-${i}`,
      })
    }
    db.exec('COMMIT')

    let queryCount = 0
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      queryCount++
      return origPrepare(sql)
    }) as typeof db.prepare

    let page: ReturnType<typeof readConversationPage>
    try {
      page = readConversationPage(db, { to: 'main', limit: 200 })
    } finally {
      db.prepare = origPrepare
    }

    assert.equal(page.items.length, 200)
    assert.ok(
      queryCount <= 5,
      `expected <= 5 SQLite queries for 200 unlinked person messages, got ${queryCount}`,
    )
    assert.equal(page.items.find((it) => it.text === 'unlinked-3')?.ticketId, 'T-U-D-3')
    assert.equal(page.items.find((it) => it.text === 'unlinked-4')?.ticketId, 'T-U-I-4')
    assert.equal(page.items.find((it) => it.text === 'unlinked-5')?.ticketId, undefined)
  } finally {
    db.close()
  }
})
