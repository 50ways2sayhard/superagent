import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { openStore, tx, type Db } from '../../src/hub/store/db.ts'
import { inspector } from '../../src/hub/inspect/index.ts'
import { createClientApi } from '../../src/api/http.ts'
import { diagnosticsRoutes } from '../../src/api/routes/diagnostics.ts'
import type { ClientApiDeps } from '../../src/api/routes/types.ts'
import { openHub } from '../../src/hub/hub.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { AcceptAllMainSession, ScriptedAgent, tempDbPath } from '../support/fakes.ts'

function instrumentDb(db: Db) {
  const queries: string[] = []
  const origPrepare = db.prepare.bind(db)
  db.prepare = ((sql: string) => {
    queries.push(sql)
    return origPrepare(sql)
  }) as typeof db.prepare
  return {
    queries,
    reset() {
      queries.length = 0
    },
  }
}

function seedTicket(
  db: Db,
  opts: {
    id: string
    shortName: string
    createdAt: number
    ended?: string | null
    archived?: string | null
    title?: string
    input?: { title?: string; text?: string }
    assignment?: {
      id: string
      status: string
      reportStatus?: string
      reportData?: Record<string, unknown>
    }
    journalEndedCount?: number
  },
) {
  db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
  ).run(
    opts.id,
    opts.shortName,
    JSON.stringify({ summary: opts.shortName }),
    JSON.stringify({ source: 'cli', threadId: `cli:${opts.id}` }),
    '[]',
    opts.ended ?? null,
    opts.archived ?? null,
    opts.createdAt,
  )
  if (opts.title !== undefined) {
    db.prepare('INSERT OR REPLACE INTO hub_state (key, value) VALUES (?, ?)').run(
      `ticket_title:${opts.id}`,
      opts.title,
    )
  }
  if (opts.input) {
    db.prepare('INSERT INTO input (ticket_id, item) VALUES (?, ?)').run(
      opts.id,
      JSON.stringify(opts.input),
    )
  }
  if (opts.assignment) {
    db.prepare(
      'INSERT INTO assignment (id, ticket_id, status, role, prompt, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run(
      opts.assignment.id,
      opts.id,
      opts.assignment.status,
      'work',
      'do work',
      opts.createdAt + 1,
    )
    if (opts.assignment.reportStatus) {
      db.prepare(
        'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
      ).run(
        opts.id,
        opts.assignment.id,
        opts.assignment.reportStatus,
        JSON.stringify(opts.assignment.reportData ?? { status: opts.assignment.reportStatus }),
        opts.createdAt + 2,
      )
    }
  }
  const jCount = opts.journalEndedCount ?? 0
  for (let i = 0; i < jCount; i++) {
    const aid = `${opts.id}-hist-${i}`
    db.prepare(
      'INSERT INTO assignment (id, ticket_id, status, role, prompt, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    ).run(aid, opts.id, 'ended', 'work', 'hist', opts.createdAt + 10 + i)
    db.prepare(
      'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
    ).run(
      opts.createdAt + 11 + i,
      'assignment.ended',
      opts.id,
      aid,
      JSON.stringify({ usage: { inputTokens: 100, outputTokens: 50, costUsd: 0.01 } }),
    )
  }
}

test('status() returns empty items and code 0 when workspace has no alerts or person/* tickets', () => {
  const db = openStore(tempDbPath())
  try {
    const insp = inspector({ db, now: () => 1_000_000 })
    assert.deepEqual(insp.status(), { code: 0, items: [] })
  } finally {
    db.close()
  }
})

test('status() resolves titles inline for person/* items and dead effects/outbox on open and ended tickets', () => {
  const db = openStore(tempDbPath())
  try {
    const now = () => 1_000_000
    // Open ticket with explicit ticket_title:<id> state and person/review phase
    seedTicket(db, {
      id: 'T-open-titled',
      shortName: 'open-titled',
      createdAt: 100,
      title: 'Explicit Open Title',
      assignment: { id: 'A-1', status: 'ended', reportStatus: 'ready' },
    })
    // Open ticket without ticket_title:<id>, falling back to first input text (with @mention stripped)
    seedTicket(db, {
      id: 'T-open-fallback',
      shortName: 'open-fallback',
      createdAt: 200,
      input: { text: '@superagent Fix the login redirect loop' },
      assignment: {
        id: 'A-2',
        status: 'ended',
        reportStatus: 'waiting',
        reportData: { status: 'waiting' },
      },
    })
    // Open ticket without title or input, falling back to formatted shortName
    seedTicket(db, {
      id: 'T-open-shortname',
      shortName: 'cleanup-old_cache',
      createdAt: 300,
      assignment: { id: 'A-3', status: 'ended', reportStatus: 'blocked' },
    })
    // Open working ticket (should NOT appear as ticket_needs_person)
    seedTicket(db, {
      id: 'T-open-working',
      shortName: 'working-one',
      createdAt: 400,
      title: 'Working Ticket',
      assignment: { id: 'A-4', status: 'running' },
    })
    // Ended ticket with explicit title + dead effect
    seedTicket(db, {
      id: 'T-ended-titled',
      shortName: 'ended-titled',
      createdAt: 500,
      ended: JSON.stringify({ reason: 'done' }),
      title: 'Ended Explicit Title',
    })
    // Ended ticket without ticket_title:<id>, falling back to first input title + dead outbox
    seedTicket(db, {
      id: 'T-ended-fallback',
      shortName: 'ended-fallback',
      createdAt: 600,
      ended: JSON.stringify({ reason: 'done' }),
      input: { title: 'Ended Input Title', text: 'Body text' },
    })
    // Archived ticket with dead effect (must be excluded)
    seedTicket(db, {
      id: 'T-archived',
      shortName: 'archived-one',
      createdAt: 700,
      ended: JSON.stringify({ reason: 'done' }),
      archived: JSON.stringify({ by: 'alice', at: 750 }),
      title: 'Archived Title',
    })

    // Dead effects: one on open ticket (also person/review), one on ended ticket, one on archived ticket, one without ticketId, one with nonexistent ticketId
    db.prepare(
      'INSERT INTO effect (kind, payload, next_at, done, last_error) VALUES (?, ?, ?, -1, ?)',
    ).run('title', JSON.stringify({ ticketId: 'T-open-titled' }), 100, 'err-open')
    db.prepare(
      'INSERT INTO effect (kind, payload, next_at, done, last_error) VALUES (?, ?, ?, -1, ?)',
    ).run('relay', JSON.stringify({ ticketId: 'T-ended-titled' }), 100, 'err-ended')
    db.prepare(
      'INSERT INTO effect (kind, payload, next_at, done, last_error) VALUES (?, ?, ?, -1, ?)',
    ).run('relay', JSON.stringify({ ticketId: 'T-archived' }), 100, 'err-archived')
    db.prepare(
      'INSERT INTO effect (kind, payload, next_at, done, last_error) VALUES (?, ?, ?, -1, ?)',
    ).run('eval', JSON.stringify({}), 100, 'err-global')
    db.prepare(
      'INSERT INTO effect (kind, payload, next_at, done, last_error) VALUES (?, ?, ?, -1, ?)',
    ).run('title', JSON.stringify({ ticketId: 'T-missing' }), 100, 'err-missing')
    // Dead outbox on ended fallback ticket
    db.prepare(
      'INSERT INTO outbox (address, ticket_id, body, next_at, sent, last_error) VALUES (?, ?, ?, ?, -1, ?)',
    ).run(
      JSON.stringify({ source: 'cli', threadId: 'cli:T-ended-fallback' }),
      'T-ended-fallback',
      'hello',
      100,
      'err-outbox',
    )

    const insp = inspector({ db, now })
    const st = insp.status()
    const ticketById = new Map(insp.tickets().map((t) => [t.id, t]))

    assert.equal(st.code, 2)

    const personItems = st.items.filter((i) => i.kind === 'ticket_needs_person')
    assert.deepEqual(
      personItems.map((i) => ({ ticketId: i.ticketId, phase: i.phase, title: i.title })),
      [
        { ticketId: 'T-open-titled', phase: 'person/review', title: 'Explicit Open Title' },
        {
          ticketId: 'T-open-fallback',
          phase: 'person/answer',
          title: 'Fix the login redirect loop',
        },
        { ticketId: 'T-open-shortname', phase: 'person/blocked', title: 'Cleanup old cache' },
      ],
    )
    // Exact parity with inspect.tickets()
    for (const item of personItems) {
      const tv = ticketById.get(item.ticketId!)!
      assert.equal(item.phase, tv.phase)
      assert.equal(item.title, tv.title)
    }

    const deadEffects = st.items.filter((i) => i.kind === 'effect_gave_up')
    assert.deepEqual(
      deadEffects.map((i) => ({ ticketId: i.ticketId, title: i.title, error: i.error })),
      [
        { ticketId: 'T-open-titled', title: 'Explicit Open Title', error: 'err-open' },
        { ticketId: 'T-ended-titled', title: 'Ended Explicit Title', error: 'err-ended' },
        { ticketId: undefined, title: undefined, error: 'err-global' },
        { ticketId: 'T-missing', title: undefined, error: 'err-missing' },
      ],
    )

    const deadOutbox = st.items.filter((i) => i.kind === 'outbox_gave_up')
    assert.deepEqual(
      deadOutbox.map((i) => ({ ticketId: i.ticketId, title: i.title, error: i.error })),
      [{ ticketId: 'T-ended-fallback', title: 'Ended Input Title', error: 'err-outbox' }],
    )
  } finally {
    db.close()
  }
})

test('inspect.status() and GET /api/v1/status query counts stay bounded when ended and archived tickets grow', async (t) => {
  const dbPath = tempDbPath()
  const db = openStore(dbPath)
  t.after(() => db.close())

  const now = () => 1_000_000
  // Seed 5 open tickets (3 working, 2 person/review)
  for (let i = 0; i < 3; i++) {
    seedTicket(db, {
      id: `T-open-work-${i}`,
      shortName: `open-work-${i}`,
      createdAt: 1_000 + i,
      title: `Open Work ${i}`,
      assignment: { id: `A-open-work-${i}`, status: 'running' },
    })
  }
  for (let i = 0; i < 2; i++) {
    seedTicket(db, {
      id: `T-open-rev-${i}`,
      shortName: `open-rev-${i}`,
      createdAt: 2_000 + i,
      title: `Open Review ${i}`,
      assignment: { id: `A-open-rev-${i}`, status: 'ended', reportStatus: 'ready' },
    })
  }

  const spy = instrumentDb(db)
  const insp = inspector({ db, now })
  let ticketsCalls = 0
  const routeDeps = {
    inspect: {
      ...insp,
      tickets: () => {
        ticketsCalls++
        return insp.tickets()
      },
    },
  } as unknown as ClientApiDeps

  // Baseline measurement with 0 ended/archived tickets
  spy.reset()
  const baselineStatus = insp.status()
  const baselineQueries = [...spy.queries]

  spy.reset()
  const baselineRouteStatus = await diagnosticsRoutes.status.run(
    routeDeps,
    { login: 'alice', admin: true, scope: 'full' },
    {},
  )
  const baselineRouteQueries = [...spy.queries]

  assert.equal(ticketsCalls, 0)
  assert.deepEqual(baselineRouteStatus, baselineStatus)
  assert.equal(baselineRouteQueries.length, baselineQueries.length)

  // Now add 150 ended tickets and 50 archived tickets, each with 3 historical assignments + assignment.ended journal rows
  tx(db, () => {
    for (let i = 0; i < 150; i++) {
      seedTicket(db, {
        id: `T-ended-${i}`,
        shortName: `ended-${i}`,
        createdAt: 10_000 + i * 20,
        ended: JSON.stringify({ reason: 'done' }),
        title: `Ended Ticket ${i}`,
        journalEndedCount: 3,
      })
    }
    for (let i = 0; i < 50; i++) {
      seedTicket(db, {
        id: `T-arch-${i}`,
        shortName: `arch-${i}`,
        createdAt: 20_000 + i * 20,
        ended: JSON.stringify({ reason: 'done' }),
        archived: JSON.stringify({ by: 'alice', at: 25_000 + i }),
        title: `Archived Ticket ${i}`,
        journalEndedCount: 3,
      })
    }
  })

  // Re-measure after adding 200 historical tickets and 600 historical assignments
  spy.reset()
  const afterStatus = insp.status()
  const afterQueries = [...spy.queries]

  spy.reset()
  const afterRouteStatus = await diagnosticsRoutes.status.run(
    routeDeps,
    { login: 'alice', admin: true, scope: 'full' },
    {},
  )
  const afterRouteQueries = [...spy.queries]

  assert.equal(ticketsCalls, 0, 'diagnosticsRoutes.status must not call inspect.tickets()')
  assert.deepEqual(afterStatus, baselineStatus)
  assert.deepEqual(afterRouteStatus, baselineStatus)
  assert.equal(
    afterQueries.length,
    baselineQueries.length,
    `expected status() query count to stay constant (${baselineQueries.length}), got ${afterQueries.length}`,
  )
  assert.equal(afterRouteQueries.length, baselineQueries.length)
  assert.ok(
    afterQueries.length < 50,
    `expected bounded query count < 50, got ${afterQueries.length}`,
  )

  // Verify zero queries against snooze, activity, or usage journal rows
  for (const sql of afterQueries) {
    assert.doesNotMatch(sql, /\bsnooze\b/i, `unexpected snooze query in status(): ${sql}`)
    assert.doesNotMatch(sql, /\bactivity\b/i, `unexpected activity query in status(): ${sql}`)
    assert.doesNotMatch(
      sql,
      /assignment\.ended/i,
      `unexpected usage journal query in status(): ${sql}`,
    )
  }

  // Also verify real HTTP GET /api/v1/status returns the exact same payload without invoking inspect.tickets()
  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: tempDbPath() + '.work' }),
  })
  const token = hub.users.add('alice', { admin: true })
  let httpTicketsCalls = 0
  const api = createClientApi({
    ...hub.apiDeps,
    inspect: {
      ...insp,
      tickets: () => {
        httpTicketsCalls++
        return insp.tickets()
      },
    },
  })
  const server = createServer((req, res) => {
    if (req.url?.startsWith('/api/')) return api.clientApi(req, res)
    res.writeHead(404).end()
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  t.after(async () => {
    server.closeAllConnections()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
  })
  const port = (server.address() as AddressInfo).port
  spy.reset()
  const res = await fetch(`http://127.0.0.1:${port}/api/v1/status`, {
    method: 'GET',
    headers: { authorization: `Bearer ${token}` },
  })
  const body = await res.json()
  assert.equal(res.status, 200)
  assert.deepEqual(body, baselineStatus)
  assert.equal(httpTicketsCalls, 0)
  assert.equal(spy.queries.length, baselineQueries.length)
})
