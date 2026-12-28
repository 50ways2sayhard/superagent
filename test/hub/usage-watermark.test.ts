import { test } from 'node:test'
import assert from 'node:assert/strict'
import { performance } from 'node:perf_hooks'
import { openStore, tx } from '../../src/hub/store/db.ts'
import { usage, usageSummaryByTicket } from '../../src/hub/inspect/usage.ts'
import { insertJournalEntry } from '../../src/hub/repos/journal.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import { tempDbPath } from '../support/fakes.ts'

test('usage() and usageSummaryByTicket() preserve warm and incremental parity across shared sessions, null session_ref, null ticket_id, and zero-usage tickets', () => {
  const db = openStore(':memory:')
  try {
    const ctx = { db, now: () => 10_000 }
    db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, created_at)
       VALUES ('T-1', 't1', 'm1', '{}', 1000),
              ('T-2', 't2', 'm2', '{}', 2000),
              ('T-3', 't3', 'm3', '{}', 3000)`,
    ).run()
    setState(db, 'ticket_title:T-1', 'First Ticket')
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at)
       VALUES ('A-1', 'T-1', 'ended', 'work', 'p', 'S-shared', 1000),
              ('A-2', 'T-1', 'ended', 'work', 'p', 'S-shared', 2000),
              ('A-3', 'T-2', 'ended', 'work', 'p', 'S-shared', 3000),
              ('A-4', 'T-2', 'ended', 'work', 'p', NULL, 4000),
              ('A-5', 'T-3', 'ended', 'work', 'p', NULL, 4500)`,
    ).run()

    // Empty DB cold + warm
    const emptyCold = usage(ctx)
    const emptyWarm = usage(ctx)
    assert.deepEqual(emptyCold, {
      runs: 0,
      durationMs: 0,
      inputTokens: 0,
      outputTokens: 0,
      costUsd: 0,
      tickets: [],
    })
    assert.deepEqual(emptyWarm, emptyCold)
    assert.equal(usageSummaryByTicket(ctx).size, 0)

    // Initial batch: shared cumulative session across T-1 and T-2, null session_ref fallback, null ticket_id row, zero-usage T-3.
    insertJournalEntry(db, {
      at: 1000,
      kind: 'assignment.ended',
      ticketId: 'T-1',
      assignmentId: 'A-1',
      data: {
        outcome: 'ok',
        durationMs: 100,
        usage: { inputTokens: 100, outputTokens: 20, costUsd: 0.1111114, cumulative: true },
      },
    })
    insertJournalEntry(db, {
      at: 2000,
      kind: 'assignment.ended',
      ticketId: 'T-1',
      assignmentId: 'A-2',
      data: {
        outcome: 'error',
        durationMs: 250,
        usage: { inputTokens: 300, outputTokens: 60, costUsd: 0.3333336, cumulative: true },
      },
    })
    insertJournalEntry(db, {
      at: 3000,
      kind: 'assignment.ended',
      ticketId: 'T-2',
      assignmentId: 'A-3',
      data: {
        outcome: 'ok',
        durationMs: 150,
        usage: { inputTokens: 50, outputTokens: 10, costUsd: 0.0555555, cumulative: true },
      },
    })
    insertJournalEntry(db, {
      at: 4000,
      kind: 'assignment.ended',
      ticketId: 'T-2',
      assignmentId: 'A-4',
      data: {
        outcome: 'ok',
        durationMs: 50,
        usage: { inputTokens: 15, outputTokens: 5, costUsd: 0.01, cumulative: true },
      },
    })
    insertJournalEntry(db, {
      at: 4500,
      kind: 'assignment.ended',
      ticketId: 'T-3',
      assignmentId: 'A-5',
      data: { outcome: 'error', durationMs: 40 },
    })
    insertJournalEntry(db, {
      at: 4600,
      kind: 'assignment.ended',
      data: {
        outcome: 'error',
        durationMs: 999,
        usage: { inputTokens: 999, outputTokens: 999, costUsd: 9.99 },
      },
    })

    const coldUsage = usage(ctx)
    const warmUsage = usage(ctx)
    assert.deepEqual(warmUsage, coldUsage)
    assert.deepEqual(
      coldUsage.tickets.map((t) => t.ticketId),
      ['T-1', 'T-2', 'T-3'],
    )
    assert.equal(coldUsage.runs, 5)
    assert.equal(coldUsage.durationMs, 590)
    assert.equal(coldUsage.inputTokens, 365)
    assert.equal(coldUsage.outputTokens, 75)
    assert.equal(coldUsage.costUsd, 0.398889)

    // Parity against scoped single-ticket lookups
    for (const t of coldUsage.tickets) {
      const single = usage(ctx, t.ticketId)
      assert.equal(single.tickets.length, 1)
      assert.deepEqual(t, single.tickets[0])
    }

    const summaryCold = usageSummaryByTicket(ctx)
    const summaryWarm = usageSummaryByTicket(ctx)
    assert.deepEqual([...summaryWarm.entries()], [...summaryCold.entries()])
    assert.deepEqual(summaryCold.get('T-1'), { totalTokens: 360, costUsd: 0.333334 })
    assert.deepEqual(summaryCold.get('T-2'), { totalTokens: 80, costUsd: 0.065556 })
    // Zero-usage ticket must remain filtered out of usageSummaryByTicket
    assert.equal(summaryCold.has('T-3'), false)

    // Incremental append: update T-2's cumulative session and add non-cumulative usage to T-3
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at)
       VALUES ('A-6', 'T-2', 'ended', 'work', 'p', 'S-shared', 5000),
              ('A-7', 'T-3', 'ended', 'work', 'p', 'S-t3', 5100)`,
    ).run()
    insertJournalEntry(db, {
      at: 5000,
      kind: 'assignment.ended',
      ticketId: 'T-2',
      assignmentId: 'A-6',
      data: {
        outcome: 'ok',
        durationMs: 80,
        usage: { inputTokens: 90, outputTokens: 20, costUsd: 0.0888885, cumulative: true },
      },
    })
    insertJournalEntry(db, {
      at: 5100,
      kind: 'assignment.ended',
      ticketId: 'T-3',
      assignmentId: 'A-7',
      data: {
        outcome: 'ok',
        durationMs: 60,
        usage: { inputTokens: 10, outputTokens: 5, costUsd: 0 },
      },
    })
    // Another null ticket_id row after incremental writes
    insertJournalEntry(db, {
      at: 5200,
      kind: 'assignment.ended',
      data: { outcome: 'error', durationMs: 500, usage: { inputTokens: 500, outputTokens: 500 } },
    })

    const afterInc = usage(ctx)
    const afterIncWarm = usage(ctx)
    assert.deepEqual(afterIncWarm, afterInc)
    assert.deepEqual(
      afterInc.tickets.map((t) => t.ticketId),
      ['T-1', 'T-2', 'T-3'],
    )
    for (const t of afterInc.tickets) {
      const single = usage(ctx, t.ticketId)
      assert.equal(single.tickets.length, 1)
      assert.deepEqual(t, single.tickets[0])
    }
    const summaryAfter = usageSummaryByTicket(ctx)
    assert.deepEqual(summaryAfter.get('T-1'), { totalTokens: 360, costUsd: 0.333334 })
    assert.deepEqual(summaryAfter.get('T-2'), { totalTokens: 130, costUsd: 0.098888 })
    assert.deepEqual(summaryAfter.get('T-3'), { totalTokens: 15 })
  } finally {
    db.close()
  }
})

test('usage() and usageSummaryByTicket() observe incremental writes from a second SQLite connection', () => {
  const dbPath = tempDbPath()
  const db1 = openStore(dbPath)
  const db2 = openStore(dbPath)
  try {
    db1
      .prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, created_at) VALUES ('T-1', 't1', 'm1', '{}', 1000)",
      )
      .run()
    db1
      .prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at) VALUES ('A-1', 'T-1', 'ended', 'work', 'p', 'S-1', 1000)",
      )
      .run()
    insertJournalEntry(db1, {
      at: 1000,
      kind: 'assignment.ended',
      ticketId: 'T-1',
      assignmentId: 'A-1',
      data: {
        outcome: 'ok',
        durationMs: 100,
        usage: { inputTokens: 100, outputTokens: 10, costUsd: 0.01, cumulative: true },
      },
    })

    const u1 = usage({ db: db1, now: () => 2000 })
    const s1 = usageSummaryByTicket({ db: db1, now: () => 2000 })
    assert.equal(u1.runs, 1)
    assert.equal(u1.inputTokens, 100)
    assert.deepEqual(s1.get('T-1'), { totalTokens: 110, costUsd: 0.01 })

    // Write new rows through the second SQLite connection
    db2
      .prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at) VALUES ('A-2', 'T-1', 'ended', 'work', 'p', 'S-1', 2000)",
      )
      .run()
    insertJournalEntry(db2, {
      at: 2000,
      kind: 'assignment.ended',
      ticketId: 'T-1',
      assignmentId: 'A-2',
      data: {
        outcome: 'ok',
        durationMs: 200,
        usage: { inputTokens: 250, outputTokens: 30, costUsd: 0.03, cumulative: true },
      },
    })

    const u2 = usage({ db: db1, now: () => 3000 })
    const s2 = usageSummaryByTicket({ db: db1, now: () => 3000 })
    assert.equal(u2.runs, 2)
    assert.equal(u2.durationMs, 300)
    assert.equal(u2.inputTokens, 250)
    assert.equal(u2.outputTokens, 30)
    assert.equal(u2.costUsd, 0.03)
    assert.deepEqual(s2.get('T-1'), { totalTokens: 280, costUsd: 0.03 })
  } finally {
    db2.close()
    db1.close()
  }
})

test('warm unscoped usage() and usageSummaryByTicket() run one incremental query returning zero rows, skip full assignment scan, and scale flatly from 500 to 5,000 journal rows', () => {
  const seedUsageDb = (rowCount: number) => {
    const db = openStore(':memory:')
    tx(db, () => {
      const ticketCount = 25
      const insertTicket = db.prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, created_at) VALUES (?, ?, 'm', '{}', ?)",
      )
      for (let i = 0; i < ticketCount; i++) {
        insertTicket.run(`T-${i}`, `t${i}`, 1000 + i)
      }
      const insertAssign = db.prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at) VALUES (?, ?, 'ended', 'work', 'p', ?, ?)",
      )
      for (let i = 0; i < rowCount; i++) {
        const ticketId = `T-${i % ticketCount}`
        const assignId = `A-${i}`
        const sessionRef = i % 3 === 0 ? null : `S-${ticketId}-${i % 4}`
        insertAssign.run(assignId, ticketId, sessionRef, 2000 + i)
        insertJournalEntry(db, {
          at: 2000 + i,
          kind: 'assignment.ended',
          ticketId,
          assignmentId: assignId,
          data: {
            outcome: 'ok',
            durationMs: 100 + (i % 50),
            usage: {
              inputTokens: 100 + i,
              outputTokens: 20 + (i % 10),
              costUsd: 0.001,
              cumulative: i % 3 !== 0,
            },
          },
        })
      }
    })
    return db
  }

  const measureWarmMedianMs = (fn: () => void, iterations = 25): number => {
    // Prime JIT and caches
    for (let i = 0; i < 3; i++) fn()
    const samples: number[] = []
    for (let i = 0; i < iterations; i++) {
      const t0 = performance.now()
      fn()
      samples.push(performance.now() - t0)
    }
    samples.sort((a, b) => a - b)
    return samples[Math.floor(samples.length / 2)]
  }

  const db500 = seedUsageDb(500)
  const db5000 = seedUsageDb(5000)
  try {
    const ctx500 = { db: db500, now: () => 100_000 }
    const ctx5000 = { db: db5000, now: () => 100_000 }

    // Verify SQL queries on cold, warm, and +1 incremental calls on db500
    const recorded: { sql: string; rowCount: number }[] = []
    const origPrepare = db500.prepare.bind(db500)
    ;(db500 as unknown as { prepare: typeof db500.prepare }).prepare = ((sql: string) => {
      const stmt = origPrepare(sql)
      const origAll = stmt.all.bind(stmt)
      stmt.all = ((...args: unknown[]) => {
        const rows = origAll(...(args as [])) as unknown[]
        recorded.push({ sql, rowCount: rows.length })
        return rows
      }) as typeof stmt.all
      return stmt
    }) as typeof db500.prepare

    try {
      // Cold call reads 500 rows via listAssignmentEndedRowsSince and skips SELECT id, session_ref FROM assignment
      usageSummaryByTicket(ctx500)
      assert.equal(
        recorded.some((q) => /SELECT\s+id,\s*session_ref\s+FROM\s+assignment\b/i.test(q.sql)),
        false,
      )
      const coldEnded = recorded.filter((q) => /assignment\.ended/i.test(q.sql))
      assert.equal(coldEnded.length, 1)
      assert.equal(coldEnded[0].rowCount, 500)

      // Warm usageSummaryByTicket call runs one query returning 0 rows
      recorded.length = 0
      usageSummaryByTicket(ctx500)
      assert.equal(recorded.length, 1)
      assert.match(recorded[0].sql, /assignment\.ended/i)
      assert.match(recorded[0].sql, /j\.seq\s*>\s*\?/i)
      assert.equal(recorded[0].rowCount, 0)

      // Warm usage() call also runs one assignment.ended query returning 0 rows and skips full assignment scan
      recorded.length = 0
      usage(ctx500)
      assert.equal(
        recorded.some((q) => /SELECT\s+id,\s*session_ref\s+FROM\s+assignment\b/i.test(q.sql)),
        false,
      )
      const warmUsageEnded = recorded.filter((q) => /assignment\.ended/i.test(q.sql))
      assert.equal(warmUsageEnded.length, 1)
      assert.equal(warmUsageEnded[0].rowCount, 0)

      // Appending 1 new row reads only 1 row on the next call
      db500
        .prepare(
          "INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at) VALUES ('A-new', 'T-0', 'ended', 'work', 'p', 'S-T-0-1', 9000)",
        )
        .run()
      insertJournalEntry(db500, {
        at: 9000,
        kind: 'assignment.ended',
        ticketId: 'T-0',
        assignmentId: 'A-new',
        data: {
          outcome: 'ok',
          durationMs: 120,
          usage: { inputTokens: 9999, outputTokens: 100, costUsd: 0.5, cumulative: true },
        },
      })
      recorded.length = 0
      usageSummaryByTicket(ctx500)
      assert.equal(recorded.length, 1)
      assert.equal(recorded[0].rowCount, 1)
    } finally {
      db500.prepare = origPrepare
    }

    // Warm latency must stay flat (sub-millisecond) across 500 and 5,000 journal rows
    const p50Small = measureWarmMedianMs(() => {
      usageSummaryByTicket(ctx500)
    })
    const p50Large = measureWarmMedianMs(() => {
      usageSummaryByTicket(ctx5000)
    })
    assert.ok(
      p50Large < Math.max(p50Small * 3, 2),
      `Expected flat warm usageSummaryByTicket latency from 500 (${p50Small.toFixed(3)}ms) to 5,000 (${p50Large.toFixed(3)}ms) rows`,
    )
  } finally {
    db5000.close()
    db500.close()
  }
})

test('usage() does not advance lastSeq past a malformed row or double-count preceding rows on retry', () => {
  const db = openStore(':memory:')
  try {
    const ctx = { db, now: () => 10_000 }
    db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, created_at)
       VALUES ('T-1', 't1', 'm1', '{}', 1000),
              ('T-2', 't2', 'm2', '{}', 2000)`,
    ).run()
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at)
       VALUES ('A-1', 'T-1', 'ended', 'work', 'p', NULL, 1000),
              ('A-2', 'T-2', 'ended', 'work', 'p', NULL, 2000)`,
    ).run()

    insertJournalEntry(db, {
      at: 1000,
      kind: 'assignment.ended',
      ticketId: 'T-1',
      assignmentId: 'A-1',
      data: {
        outcome: 'ok',
        durationMs: 100,
        usage: { inputTokens: 100, outputTokens: 20, costUsd: 0.01 },
      },
    })
    db.prepare(
      `INSERT INTO journal (at, kind, ticket_id, assignment_id, data)
       VALUES (2000, 'assignment.ended', 'T-2', 'A-2', 'null')`,
    ).run()

    // First call throws on the malformed row, leaving lastSeq at A-1 (not skipping A-2)
    assert.throws(() => usage(ctx), TypeError)
    // Retrying still hits the malformed row rather than silently skipping it
    assert.throws(() => usage(ctx), TypeError)

    // Repair the malformed row and verify A-1 is not double-counted and A-2 is folded once
    db.prepare(`UPDATE journal SET data = ? WHERE assignment_id = 'A-2'`).run(
      JSON.stringify({
        outcome: 'ok',
        durationMs: 200,
        usage: { inputTokens: 50, outputTokens: 10, costUsd: 0.02 },
      }),
    )

    const result = usage(ctx)
    assert.equal(result.runs, 2)
    assert.equal(result.durationMs, 300)
    assert.equal(result.inputTokens, 150)
    assert.equal(result.outputTokens, 30)
    assert.equal(result.costUsd, 0.03)
    assert.deepEqual(
      result.tickets.map((t) => ({ ticketId: t.ticketId, runs: t.runs })),
      [
        { ticketId: 'T-1', runs: 1 },
        { ticketId: 'T-2', runs: 1 },
      ],
    )
  } finally {
    db.close()
  }
})
