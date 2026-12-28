import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DEFAULT_SETTINGS, DEFAULT_TIMING } from '../../src/config/defaults.ts'
import { openHub } from '../../src/hub/hub.ts'
import { sweepAutoArchive } from '../../src/hub/engine/assignments.ts'
import { sweepStalledTickets } from '../../src/hub/engine/stall.ts'
import { sweepExpiredSnoozes } from '../../src/hub/services/snooze.ts'
import { hasSnoozeTable, upsertSnooze } from '../../src/hub/repos/snooze.ts'
import { getStateJson } from '../../src/hub/repos/kv.ts'
import { getTicketLifecycle } from '../../src/hub/repos/tickets.ts'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'

const noopExecutor = {
  profiles: [],
  attach() {},
  launch() {},
  cancel() {},
  busy: () => false,
  idle: async () => {},
  close: async () => {},
}

function tempDbPath(): { dir: string; dbPath: string } {
  const dir = mkdtempSync(join(tmpdir(), 'sa-control-sweeps-'))
  return { dir, dbPath: join(dir, 'hub.db') }
}

function instrumentDb(db: Db) {
  let prepareCalls = 0
  let beginImmediateCalls = 0
  let sqliteMasterCalls = 0
  const preparedSqls: string[] = []
  const origPrepare = db.prepare.bind(db)
  const origExec = db.exec.bind(db)

  db.prepare = ((sql: string) => {
    prepareCalls += 1
    preparedSqls.push(sql)
    if (/sqlite_master/i.test(sql)) sqliteMasterCalls += 1
    return origPrepare(sql)
  }) as typeof db.prepare

  db.exec = ((sql: string) => {
    if (/BEGIN\s+IMMEDIATE/i.test(sql)) beginImmediateCalls += 1
    return origExec(sql)
  }) as typeof db.exec

  return {
    reset() {
      prepareCalls = 0
      beginImmediateCalls = 0
      sqliteMasterCalls = 0
      preparedSqls.length = 0
    },
    counts() {
      return {
        prepareCalls,
        beginImmediateCalls,
        sqliteMasterCalls,
        preparedSqls: [...preparedSqls],
      }
    },
    restore() {
      db.prepare = origPrepare
      db.exec = origExec
    },
  }
}

function makeCtx(
  db: Db,
  now: () => number,
  timingOverrides: Partial<typeof DEFAULT_TIMING> = {},
): Ctx {
  return {
    db,
    now,
    allowlist: ['alice'],
    roles: [],
    projects: [],
    rules: [],
    policyVersion: 'v1',
    settings: DEFAULT_SETTINGS,
    timing: { ...DEFAULT_TIMING, ...timingOverrides },
    sources: new Map(),
    mainSession: { route: async () => [] },
    executor: {
      profiles: [],
      attach() {},
      launch() {},
      cancel() {},
      busy: () => false,
      idle: async () => {},
      close: async () => {},
    },
  }
}

test('auto-archive candidate query uses partial index ticket_ended_unarchived instead of SCAN ticket', () => {
  const { dir, dbPath } = tempDbPath()
  const db = openStore(dbPath)
  try {
    const plan = db
      .prepare(
        `EXPLAIN QUERY PLAN
         SELECT t.id
         FROM ticket t
         WHERE t.ended IS NOT NULL
           AND t.archived IS NULL
           AND COALESCE(
             (SELECT j.at FROM journal j WHERE j.ticket_id = t.id AND j.kind = 'ticket.ended' ORDER BY j.seq DESC LIMIT 1),
             t.created_at
           ) <= ?`,
      )
      .all(1_000_000) as { detail: string }[]
    const details = plan.map((r) => r.detail)
    assert.ok(
      details.some(
        (d) =>
          d.includes('USING INDEX ticket_ended_unarchived') ||
          d.includes('USING COVERING INDEX ticket_ended_unarchived'),
      ),
      `expected partial index ticket_ended_unarchived in EXPLAIN QUERY PLAN, got: ${details.join(' | ')}`,
    )
    assert.equal(
      details.some((d) => /^SCAN ticket\b/i.test(d)),
      false,
      `must not perform full SCAN ticket, got: ${details.join(' | ')}`,
    )
  } finally {
    db.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('sweepAutoArchive skips BEGIN IMMEDIATE with zero eligible tickets and batches read query', () => {
  const { dir, dbPath } = tempDbPath()
  const db = openStore(dbPath)
  const baseNow = 1_700_000_000_000
  const now = baseNow
  try {
    const insTicket = db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES (?, ?, '{}', '{}', '[]', ?, NULL, 'ended', '{}', ?)",
    )
    const insJournal = db.prepare(
      "INSERT INTO journal (at, kind, ticket_id, data) VALUES (?, 'ticket.ended', ?, '{}')",
    )
    for (let i = 0; i < 40; i++) {
      insTicket.run(`T-RECENT-${i}`, `recent-${i}`, 'ready', baseNow - 60_000)
      insJournal.run(baseNow - 10_000, `T-RECENT-${i}`)
    }

    const c = makeCtx(db, () => now, { autoArchiveAfterMs: 60 * 60_000 })
    const inst = instrumentDb(db)

    // Zero eligible tickets -> 1 read query, 0 BEGIN IMMEDIATE locks.
    const archivedIdle = sweepAutoArchive(c)
    const idleCounts = inst.counts()
    assert.equal(archivedIdle, 0)
    assert.equal(
      idleCounts.beginImmediateCalls,
      0,
      'idle sweepAutoArchive must not acquire BEGIN IMMEDIATE',
    )
    assert.equal(idleCounts.prepareCalls, 1, 'idle sweepAutoArchive must run exactly 1 read query')

    // Add 2 eligible tickets: one via journal ticket.ended timestamp, one falling back to created_at.
    inst.restore()
    insTicket.run('T-DUE-JOURNAL', 'due-j', 'ready', baseNow)
    insJournal.run(baseNow - 2 * 60 * 60_000, 'T-DUE-JOURNAL')
    insTicket.run('T-DUE-CREATED', 'due-c', 'ready', baseNow - 2 * 60 * 60_000)

    const archivedDue = sweepAutoArchive(c)
    assert.equal(archivedDue, 2)
    assert.notEqual(getTicketLifecycle(db, 'T-DUE-JOURNAL')?.archived, null)
    assert.notEqual(getTicketLifecycle(db, 'T-DUE-CREATED')?.archived, null)
    assert.equal(getTicketLifecycle(db, 'T-RECENT-0')?.archived, null)

    const autoArchivedEvents = db
      .prepare(
        "SELECT ticket_id FROM journal WHERE kind = 'ticket.auto_archived' ORDER BY ticket_id",
      )
      .all() as { ticket_id: string }[]
    assert.deepEqual(
      autoArchivedEvents.map((e) => e.ticket_id),
      ['T-DUE-CREATED', 'T-DUE-JOURNAL'],
    )
  } finally {
    db.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('sweepStalledTickets runs 1 batched read query without per-assignment queries or context parsing', () => {
  const { dir, dbPath } = tempDbPath()
  const db = openStore(dbPath)
  const baseNow = 1_700_000_000_000
  const now = baseNow
  try {
    const insTicket = db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES (?, ?, '{}', '{}', '[]', NULL, NULL, 'working', '{}', ?)",
    )
    const insAssign = db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES (?, ?, 'running', 'work', 'p', ?, ?)",
    )
    const insAct = db.prepare(
      "INSERT INTO activity (ticket_id, assignment_id, kind, text, at) VALUES (?, ?, 'tool', 'step', ?)",
    )
    const insRep = db.prepare(
      "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, 'progress', '{}', ?)",
    )

    // Store deliberately invalid JSON in assignment.context to prove sweepStalledTickets does not parse it.
    for (let i = 0; i < 25; i++) {
      const tid = `T-ACT-${i}`
      const aid = `A-ACT-${i}`
      insTicket.run(tid, `active-${i}`, baseNow - 60_000)
      insAssign.run(aid, tid, '{not-valid-json', baseNow - 60_000)
      insAct.run(tid, aid, baseNow - 5_000)
      insRep.run(tid, aid, baseNow - 2_000)
    }

    const c = makeCtx(db, () => now, { silentAfterMs: 30 * 60_000 })
    const inst = instrumentDb(db)

    const markedIdle = sweepStalledTickets(c)
    const idleCounts = inst.counts()
    assert.equal(markedIdle, 0)
    assert.equal(
      idleCounts.beginImmediateCalls,
      0,
      'idle sweepStalledTickets must not acquire BEGIN IMMEDIATE',
    )
    assert.equal(
      idleCounts.prepareCalls,
      1,
      'idle sweepStalledTickets must run exactly 1 batched read query',
    )
    inst.restore()

    // Add one silent assignment and verify it is marked stalled on the next sweep.
    insTicket.run('T-SILENT', 'silent', baseNow - 40 * 60_000)
    insAssign.run('A-SILENT', 'T-SILENT', '{not-valid-json', baseNow - 40 * 60_000)

    assert.equal(sweepStalledTickets(c), 1)
    const info = getStateJson<{ reason: string; silentMs: number }>(db, 'ticket_stalled:T-SILENT')
    assert.equal(info?.reason, 'no_progress')
    assert.ok((info?.silentMs ?? 0) >= 40 * 60_000)

    // Subsequent sweep excludes already-stalled ticket in SQL and runs 1 read query, 0 writes.
    const inst2 = instrumentDb(db)
    assert.equal(sweepStalledTickets(c), 0)
    assert.equal(inst2.counts().prepareCalls, 1)
    assert.equal(inst2.counts().beginImmediateCalls, 0)
    inst2.restore()
  } finally {
    db.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('hasSnoozeTable caches per Db instance and sweepExpiredSnoozes keeps 1-second resolution', () => {
  const { dir, dbPath } = tempDbPath()
  const db = openStore(dbPath)
  let now = 1_700_000_000_000
  try {
    // First call populates WeakMap cache.
    assert.equal(hasSnoozeTable(db), true)

    const c = makeCtx(db, () => now)
    const inst = instrumentDb(db)

    // Idle snooze sweep runs 1 query and 0 sqlite_master lookups.
    assert.equal(sweepExpiredSnoozes(c), 0)
    const counts = inst.counts()
    assert.equal(counts.sqliteMasterCalls, 0, 'cached hasSnoozeTable must not query sqlite_master')
    assert.equal(counts.prepareCalls, 1, 'idle sweepExpiredSnoozes must run only 1 query')
    assert.equal(counts.beginImmediateCalls, 0)
    inst.restore()

    // Insert a snooze expiring in 1 second and verify 1-second resolution works.
    db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES ('T-SNZ', 'snz', '{}', '{}', '[]', NULL, NULL, 'person/review', '{}', ?)",
    ).run(now)
    upsertSnooze(db, {
      targetKind: 'ticket',
      targetId: 'T-SNZ',
      snoozedUntil: now + 1000,
      snoozedBy: 'alice',
      createdAt: now,
    })
    assert.equal(sweepExpiredSnoozes(c), 0)
    now += 1000
    assert.equal(sweepExpiredSnoozes(c), 1)
  } finally {
    db.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('runControlSweeps gates auto-archive and stall sweeps on consecutive 1-second ticks and honors short thresholds', async () => {
  const { dir, dbPath } = tempDbPath()
  let now = 1_700_000_000_000
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice'],
    sources: [],
    mainSession: { route: async () => [] },
    executor: noopExecutor,
    timing: {
      autoArchiveAfterMs: 7 * 24 * 60 * 60_000,
      silentAfterMs: 30 * 60_000,
      memoryConsolidationIdleMs: 30 * 60_000,
    },
  })

  try {
    // Seed an already-eligible ended ticket and an already-silent running assignment directly in the DB
    // so we can observe exact tick-by-tick gating of sweepAutoArchive (60s) and sweepStalledTickets (15s).
    const rw = openStore(dbPath)
    try {
      rw.prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES ('T-OLD-END', 'old-end', '{}', '{}', '[]', 'ready', NULL, 'ended', '{}', ?)",
      ).run(now - 10 * 24 * 60 * 60_000)
      rw.prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES ('T-OLD-RUN', 'old-run', '{}', '{}', '[]', NULL, NULL, 'working', '{}', ?)",
      ).run(now - 45 * 60_000)
      rw.prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-OLD-RUN', 'T-OLD-RUN', 'running', 'work', 'p', '[]', ?)",
      ).run(now - 45 * 60_000)
    } finally {
      rw.close()
    }

    // Consecutive 1-second ticks (< 15s) must NOT fire gated stall or auto-archive sweeps.
    for (let i = 0; i < 5; i++) {
      now += 1000
      await hub.drain()
    }
    const ro1 = openStore(dbPath, { readOnly: true })
    try {
      assert.equal(
        getStateJson(ro1, 'ticket_stalled:T-OLD-RUN'),
        undefined,
        'stall sweep must be gated on consecutive 1s ticks',
      )
      assert.equal(
        getTicketLifecycle(ro1, 'T-OLD-END')?.archived,
        null,
        'auto-archive sweep must be gated on consecutive 1s ticks',
      )
    } finally {
      ro1.close()
    }

    // At +15s total elapsed -> stall sweep fires, auto-archive still gated (< 60s).
    now += 10_000
    await hub.drain()
    const ro2 = openStore(dbPath, { readOnly: true })
    try {
      assert.equal(
        getStateJson<{ reason: string }>(ro2, 'ticket_stalled:T-OLD-RUN')?.reason,
        'no_progress',
        'stall sweep must fire once 15s cadence elapses',
      )
      assert.equal(
        getTicketLifecycle(ro2, 'T-OLD-END')?.archived,
        null,
        'auto-archive must still be gated before 60s',
      )
    } finally {
      ro2.close()
    }

    // At +60s total elapsed -> auto-archive sweep fires.
    now += 45_000
    await hub.drain()
    const ro3 = openStore(dbPath, { readOnly: true })
    try {
      assert.notEqual(
        getTicketLifecycle(ro3, 'T-OLD-END')?.archived,
        null,
        'auto-archive sweep must fire once 60s cadence elapses',
      )
    } finally {
      ro3.close()
    }
  } finally {
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }

  // Verify short configured thresholds derive shorter cadences without waiting 15s / 60s.
  const shortTmp = tempDbPath()
  let shortNow = 1_700_000_000_000
  const shortHub = openHub({
    dbPath: shortTmp.dbPath,
    now: () => shortNow,
    allowlist: ['alice'],
    sources: [],
    mainSession: { route: async () => [] },
    executor: noopExecutor,
    timing: {
      autoArchiveAfterMs: 2_000,
      silentAfterMs: 3_000,
    },
  })
  try {
    const rw = openStore(shortTmp.dbPath)
    try {
      rw.prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES ('T-SHORT-END', 'short-end', '{}', '{}', '[]', 'ready', NULL, 'ended', '{}', ?)",
      ).run(shortNow - 5_000)
      rw.prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, phase, placement, created_at) VALUES ('T-SHORT-RUN', 'short-run', '{}', '{}', '[]', NULL, NULL, 'working', '{}', ?)",
      ).run(shortNow - 5_000)
      rw.prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-SHORT-RUN', 'T-SHORT-RUN', 'running', 'work', 'p', '[]', ?)",
      ).run(shortNow - 5_000)
    } finally {
      rw.close()
    }

    shortNow += 2_000
    await shortHub.drain()
    const roA = openStore(shortTmp.dbPath, { readOnly: true })
    try {
      assert.notEqual(
        getTicketLifecycle(roA, 'T-SHORT-END')?.archived,
        null,
        'short autoArchiveAfterMs cadence must fire at 2s',
      )
      assert.equal(
        getStateJson(roA, 'ticket_stalled:T-SHORT-RUN'),
        undefined,
        'short silentAfterMs cadence must wait until 3s',
      )
    } finally {
      roA.close()
    }

    shortNow += 1_000
    await shortHub.drain()
    const roB = openStore(shortTmp.dbPath, { readOnly: true })
    try {
      assert.equal(
        getStateJson<{ reason: string }>(roB, 'ticket_stalled:T-SHORT-RUN')?.reason,
        'no_progress',
        'short silentAfterMs cadence must fire at 3s',
      )
    } finally {
      roB.close()
    }
  } finally {
    await shortHub.close()
    rmSync(shortTmp.dir, { recursive: true, force: true })
  }
})
