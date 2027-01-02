import { test } from 'node:test'
import assert from 'node:assert/strict'
import { performance } from 'node:perf_hooks'
import { openStore, tx, type Db } from '../../src/hub/store/db.ts'
import { inspector } from '../../src/hub/inspect/index.ts'
import { usage, usageSummaryByTicket } from '../../src/hub/inspect/usage.ts'
import { insertJournalEntry } from '../../src/hub/repos/journal.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import { tempDbPath } from '../support/fakes.ts'

function referenceUsageSummaryByTicket(
  db: Db,
  filterTicketIds?: string | readonly string[],
): Map<string, { totalTokens: number; costUsd?: number }> {
  type RawEnded = { ticket_id: string | null; assignment_id: string | null; data: string }
  type RawSession = { id: string; session_ref: string | null }
  let rawRows: RawEnded[]
  let rawSessions: RawSession[]
  if (filterTicketIds === undefined) {
    rawRows = db
      .prepare(
        "SELECT ticket_id, assignment_id, data FROM journal WHERE kind = 'assignment.ended' ORDER BY seq",
      )
      .all() as unknown as RawEnded[]
    if (rawRows.length === 0) return new Map()
    rawSessions = db
      .prepare('SELECT id, session_ref FROM assignment')
      .all() as unknown as RawSession[]
  } else {
    const ids = typeof filterTicketIds === 'string' ? [filterTicketIds] : filterTicketIds
    if (ids.length === 0) return new Map()
    const placeholders = ids.map(() => '?').join(', ')
    rawRows = db
      .prepare(
        `SELECT ticket_id, assignment_id, data FROM journal WHERE kind = 'assignment.ended' AND ticket_id IN (${placeholders}) ORDER BY seq`,
      )
      .all(...ids) as unknown as RawEnded[]
    if (rawRows.length === 0) return new Map()
    rawSessions = db
      .prepare(`SELECT id, session_ref FROM assignment WHERE ticket_id IN (${placeholders})`)
      .all(...ids) as unknown as RawSession[]
  }
  const rows = rawRows.map((r) => ({
    ticketId: r.ticket_id,
    assignmentId: r.assignment_id,
    data: r.data,
  }))
  const sessions = new Map(rawSessions.map((a) => [a.id, a.session_ref]))
  const byTicket = new Map<
    string,
    {
      direct: { input: number; output: number; cost: number }
      bySession: Map<string, { input: number; output: number; cost: number }>
    }
  >()
  for (const r of rows) {
    if (!r.ticketId) continue
    let t = byTicket.get(r.ticketId)
    if (!t) {
      t = { direct: { input: 0, output: 0, cost: 0 }, bySession: new Map() }
      byTicket.set(r.ticketId, t)
    }
    const d = JSON.parse(r.data) as {
      usage?: {
        inputTokens?: number
        outputTokens?: number
        costUsd?: number
        cumulative?: boolean
      }
    }
    if (!d.usage) continue
    const u = {
      input: d.usage.inputTokens ?? 0,
      output: d.usage.outputTokens ?? 0,
      cost: d.usage.costUsd ?? 0,
    }
    const session = r.assignmentId ? (sessions.get(r.assignmentId) ?? null) : null
    if (d.usage.cumulative && session) t.bySession.set(session, u)
    else {
      t.direct.input += u.input
      t.direct.output += u.output
      t.direct.cost += u.cost
    }
  }
  const out = new Map<string, { totalTokens: number; costUsd?: number }>()
  for (const [ticketId, t] of byTicket) {
    let inp = t.direct.input
    let outTok = t.direct.output
    let cost = t.direct.cost
    for (const s of t.bySession.values()) {
      inp += s.input
      outTok += s.output
      cost += s.cost
    }
    const totalTokens = inp + outTok
    const roundedCost = Math.round(cost * 1e6) / 1e6
    if (totalTokens > 0 || roundedCost > 0) {
      out.set(ticketId, {
        totalTokens,
        ...(roundedCost > 0 ? { costUsd: roundedCost } : {}),
      })
    }
  }
  return out
}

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
    const u2Scoped = usage({ db: db1, now: () => 3000 }, 'T-1')
    const s2ScopedSingle = usageSummaryByTicket({ db: db1, now: () => 3000 }, 'T-1')
    const s2ScopedArray = usageSummaryByTicket({ db: db1, now: () => 3000 }, ['T-1', 'T-missing'])
    assert.equal(u2.runs, 2)
    assert.equal(u2.durationMs, 300)
    assert.equal(u2.inputTokens, 250)
    assert.equal(u2.outputTokens, 30)
    assert.equal(u2.costUsd, 0.03)
    assert.deepEqual(s2.get('T-1'), { totalTokens: 280, costUsd: 0.03 })
    assert.deepEqual(u2Scoped, u2)
    assert.deepEqual([...s2ScopedSingle.entries()], [...s2.entries()])
    assert.deepEqual([...s2ScopedArray.entries()], [...s2.entries()])

    // Write another row through db2 and verify a scoped read alone observes it immediately
    db2
      .prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at) VALUES ('A-3', 'T-1', 'ended', 'work', 'p', 'S-1', 3000)",
      )
      .run()
    insertJournalEntry(db2, {
      at: 3000,
      kind: 'assignment.ended',
      ticketId: 'T-1',
      assignmentId: 'A-3',
      data: {
        outcome: 'ok',
        durationMs: 150,
        usage: { inputTokens: 400, outputTokens: 50, costUsd: 0.05, cumulative: true },
      },
    })
    const s3Scoped = usageSummaryByTicket({ db: db1, now: () => 4000 }, ['T-1'])
    const u3Scoped = usage({ db: db1, now: () => 4000 }, 'T-1')
    assert.deepEqual(s3Scoped.get('T-1'), { totalTokens: 450, costUsd: 0.05 })
    assert.equal(u3Scoped.runs, 3)
    assert.equal(u3Scoped.durationMs, 450)
    assert.equal(u3Scoped.inputTokens, 400)
    assert.equal(u3Scoped.outputTokens, 50)
    assert.equal(u3Scoped.costUsd, 0.05)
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

test('scoped usage() and usageSummaryByTicket() match full-history recomputation across shared sessions, null session_ref, null ticket_id, duplicate/reordered filter IDs, and empty arrays', () => {
  const db = openStore(':memory:')
  try {
    const ctx = { db, now: () => 10_000 }
    db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, created_at)
       VALUES ('T-1', 't1', 'm1', '{}', 1000),
              ('T-2', 't2', 'm2', '{}', 2000),
              ('T-3', 't3', 'm3', '{}', 3000),
              ('T-4', 't4', 'm4', '{}', 4000)`,
    ).run()
    setState(db, 'ticket_title:T-1', 'First Ticket')
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at)
       VALUES ('A-1', 'T-1', 'ended', 'work', 'p', 'S-shared', 1000),
              ('A-2', 'T-1', 'ended', 'work', 'p', 'S-shared', 2000),
              ('A-3', 'T-2', 'ended', 'work', 'p', 'S-shared', 3000),
              ('A-4', 'T-2', 'ended', 'work', 'p', NULL, 4000),
              ('A-5', 'T-3', 'ended', 'work', 'p', NULL, 4500),
              ('A-6', 'T-4', 'ended', 'work', 'p', 'S-t4', 4600)`,
    ).run()

    // Empty filter array and unknown ticket on empty journal
    assert.equal(usageSummaryByTicket(ctx, []).size, 0)
    assert.equal(usageSummaryByTicket(ctx, 'T-missing').size, 0)
    assert.deepEqual(usage(ctx, 'T-missing'), {
      runs: 0,
      durationMs: 0,
      inputTokens: 0,
      outputTokens: 0,
      costUsd: 0,
      tickets: [],
    })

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
    // Zero-usage ticket T-3
    insertJournalEntry(db, {
      at: 4500,
      kind: 'assignment.ended',
      ticketId: 'T-3',
      assignmentId: 'A-5',
      data: { outcome: 'error', durationMs: 40 },
    })
    // Non-zero tokens with zero costUsd (costUsd must be omitted from summary)
    insertJournalEntry(db, {
      at: 4600,
      kind: 'assignment.ended',
      ticketId: 'T-4',
      assignmentId: 'A-6',
      data: {
        outcome: 'ok',
        durationMs: 30,
        usage: { inputTokens: 12, outputTokens: 8, costUsd: 0 },
      },
    })
    // Null ticket_id row must be ignored
    insertJournalEntry(db, {
      at: 4700,
      kind: 'assignment.ended',
      data: {
        outcome: 'error',
        durationMs: 999,
        usage: { inputTokens: 999, outputTokens: 999, costUsd: 9.99 },
      },
    })

    // Empty filter array after data exists
    assert.equal(usageSummaryByTicket(ctx, []).size, 0)

    // Reordered + duplicate filter IDs + unknown + zero-usage ticket
    const scopedFilter = ['T-4', 'T-2', 'T-1', 'T-2', 'T-3', 'T-missing', 'T-1', 'T-4']
    const cachedScoped = usageSummaryByTicket(ctx, scopedFilter)
    const expectedScoped = referenceUsageSummaryByTicket(db, scopedFilter)
    assert.deepEqual([...cachedScoped.entries()], [...expectedScoped.entries()])
    assert.deepEqual([...cachedScoped.keys()], ['T-1', 'T-2', 'T-4'])
    assert.deepEqual(cachedScoped.get('T-1'), { totalTokens: 360, costUsd: 0.333334 })
    assert.deepEqual(cachedScoped.get('T-2'), { totalTokens: 80, costUsd: 0.065556 })
    assert.deepEqual(cachedScoped.get('T-4'), { totalTokens: 20 })
    assert.equal(cachedScoped.has('T-3'), false)
    assert.equal(cachedScoped.has('T-missing'), false)

    // Single-ticket summary and usage() parity
    for (const id of ['T-1', 'T-2', 'T-3', 'T-4', 'T-missing']) {
      assert.deepEqual(
        [...usageSummaryByTicket(ctx, id).entries()],
        [...referenceUsageSummaryByTicket(db, id).entries()],
      )
    }
    const unscoped = usage(ctx)
    for (const t of unscoped.tickets) {
      const single = usage(ctx, t.ticketId)
      assert.deepEqual(single, {
        runs: t.runs,
        durationMs: t.durationMs,
        inputTokens: t.inputTokens,
        outputTokens: t.outputTokens,
        costUsd: t.costUsd,
        tickets: [t],
      })
    }

    // Incremental append: update T-2 cumulative session and add direct usage to T-3
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at)
       VALUES ('A-7', 'T-2', 'ended', 'work', 'p', 'S-shared', 5000),
              ('A-8', 'T-3', 'ended', 'work', 'p', 'S-t3', 5100)`,
    ).run()
    insertJournalEntry(db, {
      at: 5000,
      kind: 'assignment.ended',
      ticketId: 'T-2',
      assignmentId: 'A-7',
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
      assignmentId: 'A-8',
      data: {
        outcome: 'ok',
        durationMs: 60,
        usage: { inputTokens: 10, outputTokens: 5, costUsd: 0 },
      },
    })

    const afterScoped = usageSummaryByTicket(ctx, ['T-3', 'T-2', 'T-2'])
    const expectedAfter = referenceUsageSummaryByTicket(db, ['T-3', 'T-2'])
    assert.deepEqual([...afterScoped.entries()], [...expectedAfter.entries()])
    assert.deepEqual([...afterScoped.keys()], ['T-2', 'T-3'])
    assert.deepEqual(afterScoped.get('T-2'), { totalTokens: 130, costUsd: 0.098888 })
    assert.deepEqual(afterScoped.get('T-3'), { totalTokens: 15 })
  } finally {
    db.close()
  }
})

test('warm scoped usageSummaryByTicket(), usage(id), and inspect.tickets() variants hit ticketUsageCache with one zero-row incremental query and scale flatly from 500 to 5,000 rows', () => {
  const seedScopedDb = (rowCount: number) => {
    const db = openStore(':memory:')
    const unarchivedIds: string[] = []
    tx(db, () => {
      const ticketCount = 40
      const insertTicket = db.prepare(
        `INSERT INTO ticket (id, short_name, mandate, channel, placement, archived, created_at)
         VALUES (?, ?, '{}', '{}', ?, ?, ?)`,
      )
      for (let i = 0; i < ticketCount; i++) {
        const id = `T-${i}`
        const initiator = i % 2 === 0 ? 'alice' : 'bob'
        const archived = i >= 25 ? JSON.stringify({ by: 'admin', at: 5000 + i }) : null
        if (!archived) unarchivedIds.push(id)
        insertTicket.run(id, `t${i}`, JSON.stringify({ initiator }), archived, 1000 + i)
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
    return { db, unarchivedIds }
  }

  const measureWarmMedianMs = (fn: () => void, iterations = 25): number => {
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

  const small = seedScopedDb(500)
  const large = seedScopedDb(5000)
  try {
    const ctx500 = { db: small.db, now: () => 100_000 }
    const ctx5000 = { db: large.db, now: () => 100_000 }
    const inspect500 = inspector(ctx500)

    const recorded: { sql: string; rowCount: number }[] = []
    const origPrepare = small.db.prepare.bind(small.db)
    ;(small.db as unknown as { prepare: typeof small.db.prepare }).prepare = ((sql: string) => {
      const stmt = origPrepare(sql)
      const origAll = stmt.all.bind(stmt)
      stmt.all = ((...args: unknown[]) => {
        const rows = origAll(...(args as [])) as unknown[]
        recorded.push({ sql, rowCount: rows.length })
        return rows
      }) as typeof stmt.all
      return stmt
    }) as typeof small.db.prepare

    const assertWarmZeroRowIncremental = (label: string, expectSingleQuery: boolean) => {
      assert.equal(
        recorded.some((q) => /SELECT\s+id,\s*session_ref\s+FROM\s+assignment\b/i.test(q.sql)),
        false,
        `${label} must not call listAssignmentSessionMap`,
      )
      assert.equal(
        recorded.some(
          (q) => /assignment\.ended/i.test(q.sql) && /ticket_id\s*(=|IN\b)/i.test(q.sql),
        ),
        false,
        `${label} must not call listAssignmentEndedJournalRows`,
      )
      const endedQueries = recorded.filter((q) => /assignment\.ended/i.test(q.sql))
      assert.equal(
        endedQueries.length,
        1,
        `${label} should run one incremental assignment.ended query`,
      )
      assert.match(endedQueries[0].sql, /j\.seq\s*>\s*\?/i)
      assert.equal(endedQueries[0].rowCount, 0, `${label} should return 0 rows on warm call`)
      if (expectSingleQuery) {
        assert.equal(recorded.length, 1, `${label} should run only one SQLite query`)
      }
    }

    try {
      // Cold scoped call primes ticketUsageCache via listAssignmentEndedRowsSince
      const coldScoped = usageSummaryByTicket(ctx500, small.unarchivedIds)
      assert.equal(coldScoped.size, small.unarchivedIds.length)
      assert.equal(
        recorded.some((q) => /SELECT\s+id,\s*session_ref\s+FROM\s+assignment\b/i.test(q.sql)),
        false,
      )
      const coldEnded = recorded.filter((q) => /assignment\.ended/i.test(q.sql))
      assert.equal(coldEnded.length, 1)
      assert.match(coldEnded[0].sql, /j\.seq\s*>\s*\?/i)
      assert.equal(coldEnded[0].rowCount, 500)

      // 1. Warm scoped usageSummaryByTicket(ctx, unarchivedIds)
      recorded.length = 0
      const warmScoped = usageSummaryByTicket(ctx500, small.unarchivedIds)
      assert.deepEqual([...warmScoped.entries()], [...coldScoped.entries()])
      assertWarmZeroRowIncremental('warm scoped usageSummaryByTicket(ids)', true)

      // 2. Warm single-ticket usageSummaryByTicket(ctx, 'T-0')
      recorded.length = 0
      const warmSingleSummary = usageSummaryByTicket(ctx500, 'T-0')
      assert.deepEqual(warmSingleSummary.get('T-0'), coldScoped.get('T-0'))
      assertWarmZeroRowIncremental('warm single-ticket usageSummaryByTicket(id)', true)

      // 3. Warm single-ticket usage(ctx, 'T-0')
      recorded.length = 0
      const warmSingleUsage = usage(ctx500, 'T-0')
      assert.equal(warmSingleUsage.tickets.length, 1)
      assert.equal(warmSingleUsage.tickets[0].ticketId, 'T-0')
      assertWarmZeroRowIncremental('warm single-ticket usage(id)', false)

      // 4. Default inspect.tickets() (unarchived)
      recorded.length = 0
      const defaultTickets = inspect500.tickets()
      assert.equal(defaultTickets.length, small.unarchivedIds.length)
      assertWarmZeroRowIncremental('default inspect.tickets()', false)

      // 5. Non-admin inspect.tickets({ initiator: 'alice' })
      recorded.length = 0
      const aliceTickets = inspect500.tickets({ initiator: 'alice' })
      assert.ok(aliceTickets.length > 0 && aliceTickets.length < small.unarchivedIds.length)
      assertWarmZeroRowIncremental('non-admin inspect.tickets({ initiator })', false)

      // 6. Paginated inspect.tickets({ limit: 20 })
      recorded.length = 0
      const pagedTickets = inspect500.tickets({ limit: 20 })
      assert.equal(pagedTickets.length, 20)
      assertWarmZeroRowIncremental('paginated inspect.tickets({ limit: 20 })', false)

      // Incremental +1 row read on scoped usageSummaryByTicket
      small.db
        .prepare(
          "INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at) VALUES ('A-new', 'T-0', 'ended', 'work', 'p', 'S-T-0-1', 9000)",
        )
        .run()
      insertJournalEntry(small.db, {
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
      const updatedScoped = usageSummaryByTicket(ctx500, ['T-0', 'T-1'])
      assert.equal(recorded.length, 1)
      assert.equal(recorded[0].rowCount, 1)
      assert.deepEqual(
        [...updatedScoped.entries()],
        [...referenceUsageSummaryByTicket(small.db, ['T-0', 'T-1']).entries()],
      )
    } finally {
      small.db.prepare = origPrepare
    }

    // Benchmark regression: warm scoped usageSummaryByTicket latency must stay flat from 500 to 5,000 rows
    const p50Small = measureWarmMedianMs(() => {
      usageSummaryByTicket(ctx500, small.unarchivedIds)
    })
    const p50Large = measureWarmMedianMs(() => {
      usageSummaryByTicket(ctx5000, large.unarchivedIds)
    })
    assert.ok(
      p50Large < Math.max(p50Small * 3, 2),
      `Expected flat warm scoped usageSummaryByTicket latency from 500 (${p50Small.toFixed(3)}ms) to 5,000 (${p50Large.toFixed(3)}ms) rows`,
    )
  } finally {
    large.db.close()
    small.db.close()
  }
})
