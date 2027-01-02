import assert from 'node:assert/strict'
import { performance } from 'node:perf_hooks'
import { test } from 'node:test'
import { openStore, tx, type Db } from '../../src/hub/store/db.ts'
import { phaseOf, phasesOf, type Phase } from '../../src/hub/store/ticket-phase.ts'
import { ticket, ticketPollState, tickets } from '../../src/hub/inspect/views.ts'
import { inspector } from '../../src/hub/inspect/index.ts'
import { status } from '../../src/hub/inspect/status.ts'
import { usage, usageSummaryByTicket } from '../../src/hub/inspect/usage.ts'
import { buildL0Brief } from '../../src/hub/inspect/brief.ts'
import {
  getLatestAssignmentSummary,
  listLatestAssignmentSummariesByTicket,
} from '../../src/hub/repos/assignments.ts'
import {
  getLatestStartedAssignee,
  listLatestStartedAssigneesByTicket,
} from '../../src/hub/repos/journal.ts'
import {
  listNonArchivedExternalIssueTicketRows,
  listTicketInspectRowsByLifecycle,
} from '../../src/hub/repos/tickets.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import { createClientApiQueries } from '../../src/hub/store/client-queries.ts'
import { conversationRoutes } from '../../src/api/routes/conversation.ts'
import { ticketRoutes } from '../../src/api/routes/tickets.ts'
import { buildLinkedTicketsIndex } from '../../src/api/routes/workspace.ts'
import type { ClientApiDeps } from '../../src/api/routes/types.ts'

function countPrepares<T>(db: Db, fn: () => T): { result: T; queries: number; sqls: string[] } {
  let queries = 0
  const sqls: string[] = []
  const orig = db.prepare.bind(db)
  const wrapped = ((...args: Parameters<Db['prepare']>) => {
    queries++
    sqls.push(String(args[0]))
    return orig(...args)
  }) as Db['prepare']
  db.prepare = wrapped
  try {
    const result = fn()
    return { result, queries, sqls }
  } finally {
    db.prepare = orig
  }
}

function insertTicketRow(
  db: Db,
  opts: {
    id: string
    shortName?: string
    mandate?: Record<string, unknown>
    placement?: Record<string, unknown> | null
    follows?: { threadId: string; url: string; closed: boolean }[]
    ended?: { reason: string } | null
    archived?: { by: string; at: number; reason?: string } | null
    createdAt?: number
  },
): void {
  db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
  ).run(
    opts.id,
    opts.shortName ?? opts.id,
    JSON.stringify(opts.mandate ?? { triggerId: `tr-${opts.id}` }),
    JSON.stringify({ source: 'cli', thread: `cli:${opts.id}` }),
    JSON.stringify(opts.follows ?? []),
    opts.ended ? JSON.stringify(opts.ended) : null,
    opts.archived ? JSON.stringify(opts.archived) : null,
    opts.placement === undefined
      ? JSON.stringify({
          capability: 'default',
          dataClass: 'internal',
          initiator: 'alice',
          source: 'cli',
        })
      : opts.placement
        ? JSON.stringify(opts.placement)
        : null,
    opts.createdAt ?? 1_000,
  )
}

function insertAssignmentRow(
  db: Db,
  opts: {
    id: string
    ticketId: string
    status: 'pending' | 'running' | 'ended'
    role?: 'work' | 'review'
    sessionRef?: string | null
    attempt?: number
    endedReason?: string | null
    failure?: string | null
    createdAt?: number
  },
): void {
  db.prepare(
    'INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, failure, ended_reason, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?)',
  ).run(
    opts.id,
    opts.ticketId,
    opts.status,
    opts.role ?? 'work',
    'do work',
    '[]',
    opts.sessionRef ?? null,
    opts.attempt ?? 1,
    opts.failure ?? null,
    opts.endedReason ?? null,
    opts.createdAt ?? 2_000,
  )
}

function insertReportRow(
  db: Db,
  opts: {
    ticketId: string
    assignmentId: string
    status: string
    data?: Record<string, unknown>
    at?: number
  },
): number {
  return Number(
    db
      .prepare(
        'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
      )
      .run(
        opts.ticketId,
        opts.assignmentId,
        opts.status,
        JSON.stringify(opts.data ?? {}),
        opts.at ?? 3_000,
      ).lastInsertRowid,
  )
}

function seedDiverseTickets(db: Db, count: number, now: number): void {
  for (let i = 0; i < count; i++) {
    const id = `T-${String(i + 1).padStart(4, '0')}`
    const bucket = i % 10
    const createdAt = 10_000 + i * 10
    const isRole = bucket >= 5
    const placement: Record<string, unknown> = {
      capability: 'default',
      dataClass: 'internal',
      initiator: i % 2 === 0 ? 'alice' : 'bob',
      source: 'cli',
      project: 'demo',
      ...(isRole ? { role: 'coder' } : {}),
    }

    insertTicketRow(db, {
      id,
      shortName: `task-${i + 1}`,
      placement,
      ended: bucket === 0 ? { reason: 'done' } : null,
      archived: bucket === 1 ? { by: 'alice', at: createdAt + 50 } : null,
      createdAt,
    })

    if (i % 3 === 0) {
      setState(db, `ticket_title:${id}`, `Titled ${id}`)
    } else {
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        id,
        `tr-${id}`,
        JSON.stringify({ title: `Input title ${id}`, text: `Body for ${id}` }),
      )
    }

    const assignId = `A-${id}`
    if (bucket === 2) {
      insertAssignmentRow(db, {
        id: assignId,
        ticketId: id,
        status: 'running',
        createdAt: createdAt + 5,
      })
    } else if (bucket === 3) {
      insertAssignmentRow(db, {
        id: assignId,
        ticketId: id,
        status: 'pending',
        createdAt: createdAt + 5,
      })
    } else if (bucket === 4) {
      insertAssignmentRow(db, {
        id: assignId,
        ticketId: id,
        status: 'ended',
        endedReason: 'unplaced',
        createdAt: createdAt + 5,
      })
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        createdAt + 6,
        'placement.waiting',
        id,
        assignId,
        JSON.stringify({
          reasons: ['no-cap'],
          rejected: [{ profileId: 'local-claude', reason: 'no-cap' }],
        }),
      )
    } else if (bucket === 5) {
      insertAssignmentRow(db, {
        id: assignId,
        ticketId: id,
        status: 'ended',
        sessionRef: `sess-${id}`,
        createdAt: createdAt + 5,
      })
      const repId = insertReportRow(db, {
        ticketId: id,
        assignmentId: assignId,
        status: 'ready',
        data: { summary: 'done' },
        at: createdAt + 10,
      })
      setState(db, `role_final_report:${id}`, String(repId))
    } else if (bucket === 6) {
      insertAssignmentRow(db, {
        id: assignId,
        ticketId: id,
        status: 'ended',
        failure: JSON.stringify({ error: 'boom' }),
        createdAt: createdAt + 5,
      })
      insertReportRow(db, {
        ticketId: id,
        assignmentId: assignId,
        status: 'failed',
        data: { summary: 'failed' },
        at: createdAt + 10,
      })
      setState(db, `role_session_failed:${id}`, JSON.stringify({ detail: 'role crash' }))
      db.prepare('INSERT INTO effect (kind, payload, next_at, done) VALUES (?, ?, ?, 0)').run(
        'retry',
        JSON.stringify({ ticketId: id, after: assignId }),
        now + 5_000,
      )
    } else if (bucket === 7) {
      db.prepare(
        `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at)
         VALUES (?, ?, 'alice', 'roles', 'update', 'L1', ?, ?, '{}', 'pending', ?, ?)`,
      ).run(
        `P-${id}`,
        `tr-${id}`,
        `Approve ${id}`,
        JSON.stringify({ items: [], sourceTicketId: id }),
        createdAt + 2,
        now + 60_000,
      )
    } else if (bucket === 8) {
      db.prepare(
        `INSERT INTO user_question (id, caller_kind, ticket_id, initiator, title, questions_json, status, created_at)
         VALUES (?, 'role', ?, 'alice', ?, ?, 'pending', ?)`,
      ).run(
        `Q-${id}`,
        id,
        `Question ${id}`,
        JSON.stringify([{ id: 'q1', prompt: 'Pick one' }]),
        createdAt + 2,
      )
    } else if (bucket === 9) {
      setState(db, `ticket_backlog:${id}`, '1')
    }

    if (bucket !== 9 && bucket !== 7 && bucket !== 8 && bucket !== 0 && bucket !== 1) {
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        createdAt + 7,
        'assignment.started',
        id,
        assignId,
        JSON.stringify({ assignee: { profile: 'local-claude', agent: 'claude-code' } }),
      )
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        createdAt + 12,
        'assignment.ended',
        id,
        assignId,
        JSON.stringify({
          durationMs: 1200,
          usage: { inputTokens: 100 + i, outputTokens: 50, costUsd: 0.01, cumulative: true },
        }),
      )
    }

    if (i > 0 && i % 7 === 0) {
      const depId = `T-${String(i).padStart(4, '0')}`
      db.prepare('INSERT INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, ?)').run(
        id,
        depId,
        createdAt,
      )
    }

    if (i % 11 === 0) {
      db.prepare(
        'INSERT INTO attention_snooze (target_kind, target_id, snoozed_until, snoozed_by, created_at) VALUES (0, ?, ?, ?, ?)',
      ).run(id, now + 60_000, 'alice', createdAt)
    }

    if (i % 5 === 0) {
      db.prepare(
        'INSERT INTO activity (ticket_id, assignment_id, kind, text, at) VALUES (?, ?, ?, ?, ?)',
      ).run(id, assignId, 'text', `step for ${id}`, createdAt + 8)
    }
  }
}

test('tickets(), status(), usage(), usageSummaryByTicket(), and buildL0Brief() run constant O(1) SQLite queries between 20 and 200 tickets', () => {
  const now = 1_000_000

  const measure = (count: number) => {
    const db = openStore(':memory:')
    try {
      seedDiverseTickets(db, count, now)
      const c = { db, now: () => now, roles: [], projects: [] }
      const ticketsRun = countPrepares(db, () => tickets(c, { includeArchived: true }))
      const statusRun = countPrepares(db, () => status(c))
      const usageRun = countPrepares(db, () => usage(c))
      const usageSummaryRun = countPrepares(db, () => usageSummaryByTicket(c))
      const briefRun = countPrepares(db, () => buildL0Brief(c))
      return {
        ticketsCount: ticketsRun.result.length,
        ticketsQueries: ticketsRun.queries,
        statusQueries: statusRun.queries,
        usageQueries: usageRun.queries,
        usageSummaryQueries: usageSummaryRun.queries,
        briefQueries: briefRun.queries,
      }
    } finally {
      db.close()
    }
  }

  const m20 = measure(20)
  const m200 = measure(200)

  assert.equal(m20.ticketsCount, 20)
  assert.equal(m200.ticketsCount, 200)

  // Constant query count: does not grow from 20 to 200 tickets.
  assert.equal(m200.ticketsQueries, m20.ticketsQueries)
  assert.ok(
    m200.ticketsQueries <= 25,
    `Expected tickets() <= 25 queries, got ${m200.ticketsQueries}`,
  )

  assert.equal(m200.statusQueries, m20.statusQueries)
  assert.ok(m200.statusQueries <= 20, `Expected status() <= 20 queries, got ${m200.statusQueries}`)

  assert.equal(m200.usageQueries, m20.usageQueries)
  assert.ok(m200.usageQueries <= 4, `Expected usage() <= 4 queries, got ${m200.usageQueries}`)

  assert.equal(m200.usageSummaryQueries, 1)
  assert.equal(m20.usageSummaryQueries, 1)

  assert.equal(m200.briefQueries, m20.briefQueries)
})

test('phasesOf() matches phaseOf() across every Phase branch and evaluates time-dependent expiry against c.now()', () => {
  const db = openStore(':memory:')
  try {
    let currentNow = 50_000
    const ctx = { db, now: () => currentNow }

    const expected = new Map<string, Phase>()

    // 1. archived
    insertTicketRow(db, { id: 'p-archived', archived: { by: 'u', at: 1000 } })
    expected.set('p-archived', 'archived')

    // 2. ended
    insertTicketRow(db, { id: 'p-ended', ended: { reason: 'done' } })
    expected.set('p-ended', 'ended')

    // 3. working via pending role_card effect
    insertTicketRow(db, { id: 'p-role-card' })
    db.prepare('INSERT INTO effect (kind, payload, next_at, done) VALUES (?, ?, ?, 0)').run(
      'role_card',
      JSON.stringify({ ticketId: 'p-role-card' }),
      1000,
    )
    expected.set('p-role-card', 'working')

    // 4. working via review_cycle
    insertTicketRow(db, { id: 'p-review-cycle' })
    setState(db, 'review_cycle:p-review-cycle', JSON.stringify({ status: 'reworking' }))
    expected.set('p-review-cycle', 'working')

    // 5. working via review running assignment
    insertTicketRow(db, { id: 'p-review-running' })
    insertAssignmentRow(db, {
      id: 'a-rev-run',
      ticketId: 'p-review-running',
      status: 'running',
      role: 'review',
    })
    expected.set('p-review-running', 'working')

    // 6. working via running work assignment
    insertTicketRow(db, { id: 'p-work-running' })
    insertAssignmentRow(db, { id: 'a-work-run', ticketId: 'p-work-running', status: 'running' })
    expected.set('p-work-running', 'working')

    // 7. working/queued via pending assignment
    insertTicketRow(db, { id: 'p-work-pending' })
    insertAssignmentRow(db, { id: 'a-work-pend', ticketId: 'p-work-pending', status: 'pending' })
    expected.set('p-work-pending', 'working/queued')

    // 8. person/answer via ticket_stopped
    insertTicketRow(db, { id: 'p-stopped' })
    setState(db, 'ticket_stopped:p-stopped', JSON.stringify({ reason: 'user paused' }))
    expected.set('p-stopped', 'person/answer')

    // 9. person/review via unplaced review assignment
    insertTicketRow(db, { id: 'p-unplaced-rev' })
    insertAssignmentRow(db, {
      id: 'a-unplaced-rev',
      ticketId: 'p-unplaced-rev',
      status: 'ended',
      role: 'review',
      endedReason: 'unplaced',
    })
    expected.set('p-unplaced-rev', 'person/review')

    // 10. person/answer via unplaced work assignment
    insertTicketRow(db, { id: 'p-unplaced-work' })
    insertAssignmentRow(db, {
      id: 'a-unplaced-work',
      ticketId: 'p-unplaced-work',
      status: 'ended',
      role: 'work',
      endedReason: 'unplaced',
    })
    expected.set('p-unplaced-work', 'person/answer')

    // 11. person/answer via placement.roleUnplaced
    insertTicketRow(db, { id: 'p-role-unplaced', placement: { roleUnplaced: 'no role worker' } })
    expected.set('p-role-unplaced', 'person/answer')

    // 12. Role: working via role_session_active
    insertTicketRow(db, { id: 'p-role-active', placement: { role: 'coder' } })
    setState(db, 'role_session_active:p-role-active', '1')
    expected.set('p-role-active', 'working')

    // 13. Role: working via queued handback trigger
    insertTicketRow(db, { id: 'p-role-handback', placement: { role: 'coder' } })
    db.prepare(
      'INSERT INTO trigger (id, thread_id, data, disposition, received_at) VALUES (?, ?, ?, ?, ?)',
    ).run(
      'tr-hb',
      'th-hb',
      JSON.stringify({ meta: { handbackFrom: 'p-role-handback' } }),
      'queued',
      1000,
    )
    expected.set('p-role-handback', 'working')

    // 14. Role: person/review via active pending proposal (expires at 60_000)
    insertTicketRow(db, { id: 'p-role-prop', placement: { role: 'coder' } })
    db.prepare(
      `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at)
       VALUES ('prop-1', 'tr-1', 'alice', 'roles', 'update', 'L1', 'Update role', ?, '{}', 'pending', 1000, 60000)`,
    ).run(JSON.stringify({ items: [], sourceTicketId: 'p-role-prop' }))
    expected.set('p-role-prop', 'person/review')

    // 15. Role: person/answer via pending question
    insertTicketRow(db, { id: 'p-role-q', placement: { role: 'coder' } })
    db.prepare(
      `INSERT INTO user_question (id, caller_kind, ticket_id, initiator, title, questions_json, status, created_at)
       VALUES ('q-1', 'role', 'p-role-q', 'alice', 'Need input', ?, 'pending', 1000)`,
    ).run(JSON.stringify([{ id: 'i1', prompt: 'What next?' }]))
    expected.set('p-role-q', 'person/answer')

    // 16. Role: final report -> ready (non-longLived = person/review, longLived = idle), blocked, failed, waiting(later=false/true)
    const roleReportCases: {
      id: string
      status: string
      data?: Record<string, unknown>
      longLived?: boolean
      phase: Phase
    }[] = [
      { id: 'p-role-rep-ready', status: 'ready', phase: 'person/review' },
      { id: 'p-role-rep-ready-ll', status: 'ready', longLived: true, phase: 'idle' },
      { id: 'p-role-rep-blocked', status: 'blocked', phase: 'person/blocked' },
      { id: 'p-role-rep-failed', status: 'failed', phase: 'person/failed' },
      { id: 'p-role-rep-wait', status: 'waiting', data: {}, phase: 'person/answer' },
      {
        id: 'p-role-rep-wait-later',
        status: 'waiting',
        data: { later: { afterSec: 60 } },
        phase: 'idle',
      },
    ]
    for (const rc of roleReportCases) {
      insertTicketRow(db, {
        id: rc.id,
        placement: { role: 'coder' },
        mandate: rc.longLived ? { longLived: 'rule-1' } : {},
      })
      insertAssignmentRow(db, { id: `a-${rc.id}`, ticketId: rc.id, status: 'ended' })
      const repId = insertReportRow(db, {
        ticketId: rc.id,
        assignmentId: `a-${rc.id}`,
        status: rc.status,
        data: rc.data,
      })
      setState(db, `role_final_report:${rc.id}`, String(repId))
      expected.set(rc.id, rc.phase)
    }

    // 17. Role: person/failed via role_session_failed
    insertTicketRow(db, { id: 'p-role-failed', placement: { role: 'coder' } })
    setState(db, 'role_session_failed:p-role-failed', JSON.stringify({ reason: 'err' }))
    expected.set('p-role-failed', 'person/failed')

    // 18. Role: idle via backlog, unmet deps, ended assignment; working/queued via no assignment
    insertTicketRow(db, { id: 'p-role-backlog', placement: { role: 'coder' } })
    setState(db, 'ticket_backlog:p-role-backlog', '1')
    expected.set('p-role-backlog', 'idle')

    insertTicketRow(db, { id: 'p-role-unmet', placement: { role: 'coder' } })
    db.prepare(
      'INSERT INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, 1000)',
    ).run('p-role-unmet', 'p-work-running')
    expected.set('p-role-unmet', 'idle')

    insertTicketRow(db, { id: 'p-role-ended-a', placement: { role: 'coder' } })
    insertAssignmentRow(db, { id: 'a-role-ended', ticketId: 'p-role-ended-a', status: 'ended' })
    expected.set('p-role-ended-a', 'idle')

    insertTicketRow(db, { id: 'p-role-queued', placement: { role: 'coder' } })
    expected.set('p-role-queued', 'working/queued')

    // 19. Non-role report cases
    const nonRoleReportCases: {
      id: string
      status: string
      data?: Record<string, unknown>
      longLived?: boolean
      phase: Phase
    }[] = [
      { id: 'p-nr-ready', status: 'ready', phase: 'person/review' },
      { id: 'p-nr-ready-ll', status: 'ready', longLived: true, phase: 'idle' },
      { id: 'p-nr-blocked', status: 'blocked', phase: 'person/blocked' },
      { id: 'p-nr-failed', status: 'failed', phase: 'person/failed' },
      { id: 'p-nr-wait', status: 'waiting', data: {}, phase: 'person/answer' },
      {
        id: 'p-nr-wait-later',
        status: 'waiting',
        data: { later: { afterSec: 60 } },
        phase: 'idle',
      },
    ]
    for (const nc of nonRoleReportCases) {
      insertTicketRow(db, {
        id: nc.id,
        placement: { source: 'cli' },
        mandate: nc.longLived ? { longLived: 'rule-2' } : {},
      })
      insertAssignmentRow(db, { id: `a-${nc.id}`, ticketId: nc.id, status: 'ended' })
      insertReportRow(db, {
        ticketId: nc.id,
        assignmentId: `a-${nc.id}`,
        status: nc.status,
        data: nc.data,
      })
      expected.set(nc.id, nc.phase)
    }

    // 20. Non-role idle via backlog, unmet deps, ended without report; working/queued via no assignment
    insertTicketRow(db, { id: 'p-nr-backlog', placement: { source: 'cli' } })
    setState(db, 'ticket_backlog:p-nr-backlog', '1')
    expected.set('p-nr-backlog', 'idle')

    insertTicketRow(db, { id: 'p-nr-unmet', placement: { source: 'cli' } })
    db.prepare(
      'INSERT INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, 1000)',
    ).run('p-nr-unmet', 'p-work-running')
    expected.set('p-nr-unmet', 'idle')

    insertTicketRow(db, { id: 'p-nr-ended-no-rep', placement: { source: 'cli' } })
    insertAssignmentRow(db, {
      id: 'a-nr-ended-no-rep',
      ticketId: 'p-nr-ended-no-rep',
      status: 'ended',
    })
    expected.set('p-nr-ended-no-rep', 'idle')

    insertTicketRow(db, { id: 'p-nr-queued', placement: { source: 'cli' } })
    expected.set('p-nr-queued', 'working/queued')

    const rows = listTicketInspectRowsByLifecycle(db, 'all')
    const bulkPhases = phasesOf(ctx, rows)
    const fallbackPhases = phasesOf(
      ctx,
      rows.map((r) => ({ id: r.id, ended: r.ended, archived: r.archived })),
    )

    for (const r of rows) {
      const single = phaseOf(ctx, r.id, r.ended, r.archived)
      const bulk = bulkPhases.get(r.id)
      const fallback = fallbackPhases.get(r.id)
      assert.equal(bulk, single, `phasesOf mismatch for ${r.id}: bulk=${bulk} single=${single}`)
      assert.equal(
        fallback,
        single,
        `phasesOf fallback mismatch for ${r.id}: fallback=${fallback} single=${single}`,
      )
      if (expected.has(r.id)) {
        assert.equal(
          bulk,
          expected.get(r.id),
          `Expected ${expected.get(r.id)} for ${r.id}, got ${bulk}`,
        )
      }
    }

    // Time-dependent proposal expiration check: advancing now past 60_000 expires prop-1.
    currentNow = 65_000
    const afterExpiry = phasesOf(ctx, rows)
    assert.equal(afterExpiry.get('p-role-prop'), phaseOf(ctx, 'p-role-prop', null, null))
    assert.equal(afterExpiry.get('p-role-prop'), 'working/queued')
  } finally {
    db.close()
  }
})

test('tickets(), usage(), usageSummaryByTicket(), status(), and buildL0Brief() produce exact parity with single-ticket lookups', () => {
  const db = openStore(':memory:')
  try {
    const now = 2_000_000
    seedDiverseTickets(db, 40, now)

    // Add a resolved proposal case on a person/review ticket without a pending proposal.
    db.prepare(
      `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at, resolved_at)
       VALUES ('prop-rej', 'tr-rej', 'alice', 'roles', 'update', 'L1', 'Old prop', ?, '{}', 'rejected', 1000, 2000, 1500)`,
    ).run(JSON.stringify({ items: [], sourceTicketId: 'T-0006' }))

    const c = { db, now: () => now, roles: [], projects: [] }

    // 1. tickets() === per-ticket ticket(c, id) byte-for-byte
    const allViews = tickets(c, { includeArchived: true })
    const rows = listTicketInspectRowsByLifecycle(db, 'all')
    assert.equal(allViews.length, rows.length)
    const singleViews = rows.map((r) => ticket(c, r.id)!)
    assert.deepStrictEqual(allViews, singleViews)

    // 2. usage() === single-ticket usage(c, id) for every ticket, and usageSummaryByTicket matches usage()
    const allUsage = usage(c)
    const summaryMap = usageSummaryByTicket(c)
    for (const u of allUsage.tickets) {
      const single = usage(c, u.ticketId)
      assert.equal(single.tickets.length, 1)
      assert.deepStrictEqual(u, single.tickets[0])
      const sum = summaryMap.get(u.ticketId)
      const totalTokens = u.inputTokens + u.outputTokens
      if (totalTokens > 0 || u.costUsd > 0) {
        assert.deepStrictEqual(sum, {
          totalTokens,
          ...(u.costUsd > 0 ? { costUsd: u.costUsd } : {}),
        })
      } else {
        assert.equal(sum, undefined)
      }
    }

    // 3. status() ticket_needs_person items match tickets(c) filtered to person/* in exact order
    const st = status(c)
    const needsPerson = st.items.filter((i) => i.kind === 'ticket_needs_person')
    const expectedNeedsPerson = allViews
      .filter((t) => t.phase.startsWith('person/'))
      .map((t) => ({
        kind: 'ticket_needs_person' as const,
        ticketId: t.id,
        phase: t.phase,
        ...(t.title ? { title: t.title } : {}),
      }))
    assert.deepStrictEqual(needsPerson, expectedNeedsPerson)

    // 4. buildL0Brief() succeeds deterministically with initiator filter and without
    const fullBrief = buildL0Brief(c)
    const aliceBrief = buildL0Brief(c, { initiator: 'alice' })
    assert.ok(fullBrief.includes('PERSON ('))
    assert.ok(fullBrief.includes('ACTIVE ('))
    assert.ok(fullBrief.includes('RECENT ('))
    assert.ok(aliceBrief.includes('PERSON ('))
  } finally {
    db.close()
  }
})

test('usage(c, ticketId) short-circuits on empty journal without querying assignment', () => {
  const db = openStore(':memory:')
  try {
    const now = 3_000_000
    tx(db, () => {
      insertTicketRow(db, { id: 'T-1', createdAt: 1_000 })
      insertTicketRow(db, { id: 'T-2', createdAt: 1_100 })
      insertTicketRow(db, { id: 'T-empty', createdAt: 1_200 })
      insertAssignmentRow(db, {
        id: 'A-1a',
        ticketId: 'T-1',
        status: 'ended',
        sessionRef: 'sess-1a',
        createdAt: 2_000,
      })
      insertAssignmentRow(db, {
        id: 'A-1b',
        ticketId: 'T-1',
        status: 'ended',
        sessionRef: null,
        createdAt: 2_100,
      })
      insertAssignmentRow(db, {
        id: 'A-2a',
        ticketId: 'T-2',
        status: 'ended',
        sessionRef: 'sess-2a',
        createdAt: 2_200,
      })
    })

    // Empty journal short-circuit: usage(c, 'T-empty') must not query the assignment table
    const c = { db, now: () => now }
    const emptyRun = countPrepares(db, () => usage(c, 'T-empty'))
    assert.deepStrictEqual(emptyRun.result, {
      runs: 0,
      durationMs: 0,
      inputTokens: 0,
      outputTokens: 0,
      costUsd: 0,
      tickets: [],
    })
    assert.equal(emptyRun.queries, 1)
    assert.ok(
      emptyRun.sqls.every((sql) => !/\bFROM\s+assignment\b/i.test(sql)),
      `Expected no assignment query on empty journal, got: ${emptyRun.sqls.join(' ; ')}`,
    )
  } finally {
    db.close()
  }
})

test('ticketPollState() matches ticket() poll fields across all phases and skips retry/dep queries on ended/archived tickets', () => {
  const db = openStore(':memory:')
  try {
    const now = 4_000_000
    const c = { db, now: () => now, projects: [] }

    tx(db, () => {
      // 1. ended (with leftover retry/dep rows to ensure they are ignored and not queried)
      insertTicketRow(db, { id: 'ps-ended', ended: { reason: 'done' } })
      db.prepare('INSERT INTO effect (kind, payload, next_at, done) VALUES (?, ?, ?, 0)').run(
        'retry',
        JSON.stringify({ ticketId: 'ps-ended', after: 'a-none' }),
        now + 5_000,
      )

      // 2. archived
      insertTicketRow(db, {
        id: 'ps-archived',
        ended: { reason: 'done' },
        archived: { by: 'alice', at: 1234, reason: 'old' },
      })

      // 3. working (normal running assignment)
      insertTicketRow(db, { id: 'ps-working' })
      insertAssignmentRow(db, { id: 'a-ps-working', ticketId: 'ps-working', status: 'running' })

      // 4. working with statusReason = handback_routing
      insertTicketRow(db, { id: 'ps-handback', placement: { role: 'coder' } })
      db.prepare(
        'INSERT INTO trigger (id, thread_id, data, disposition, received_at) VALUES (?, ?, ?, ?, ?)',
      ).run(
        'tr-ps-hb',
        'th-ps-hb',
        JSON.stringify({ meta: { handbackFrom: 'ps-handback' } }),
        'queued',
        1_000,
      )

      // 5. working/queued
      insertTicketRow(db, { id: 'ps-queued' })
      insertAssignmentRow(db, { id: 'a-ps-queued', ticketId: 'ps-queued', status: 'pending' })

      // 6. person/answer with statusReason = stopped
      insertTicketRow(db, { id: 'ps-stopped' })
      setState(db, 'ticket_stopped:ps-stopped', JSON.stringify({ reason: 'paused' }))

      // 7. person/answer with statusReason = pending_question
      insertTicketRow(db, { id: 'ps-question', placement: { role: 'coder' } })
      db.prepare(
        `INSERT INTO user_question (id, caller_kind, ticket_id, initiator, title, questions_json, status, created_at)
         VALUES ('q-ps-1', 'role', 'ps-question', 'alice', 'Need input', ?, 'pending', 1000)`,
      ).run(JSON.stringify([{ id: 'i1', prompt: 'Pick one' }]))

      // 8. person/answer without statusReason (waiting report)
      insertTicketRow(db, { id: 'ps-answer-plain' })
      insertAssignmentRow(db, { id: 'a-ps-ans', ticketId: 'ps-answer-plain', status: 'ended' })
      insertReportRow(db, {
        ticketId: 'ps-answer-plain',
        assignmentId: 'a-ps-ans',
        status: 'waiting',
        data: {},
      })

      // 9. person/review with statusReason = pending_approval
      insertTicketRow(db, { id: 'ps-approval', placement: { role: 'coder' } })
      db.prepare(
        `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at)
         VALUES ('prop-ps-1', 'tr-ps-1', 'alice', 'roles', 'update', 'L1', 'Approve change', ?, '{}', 'pending', 1000, ?)`,
      ).run(JSON.stringify({ items: [], sourceTicketId: 'ps-approval' }), now + 60_000)

      // 10. person/review without statusReason (ready report + rejected proposal)
      insertTicketRow(db, { id: 'ps-review-plain' })
      insertAssignmentRow(db, { id: 'a-ps-rev', ticketId: 'ps-review-plain', status: 'ended' })
      insertReportRow(db, {
        ticketId: 'ps-review-plain',
        assignmentId: 'a-ps-rev',
        status: 'ready',
        data: { summary: 'done' },
      })
      db.prepare(
        `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at, resolved_at)
         VALUES ('prop-ps-rej', 'tr-ps-rej', 'alice', 'roles', 'update', 'L1', 'Old prop', ?, '{}', 'rejected', 1000, 2000, 1500)`,
      ).run(JSON.stringify({ items: [], sourceTicketId: 'ps-review-plain' }))

      // 11. person/blocked
      insertTicketRow(db, { id: 'ps-blocked' })
      insertAssignmentRow(db, { id: 'a-ps-blk', ticketId: 'ps-blocked', status: 'ended' })
      insertReportRow(db, {
        ticketId: 'ps-blocked',
        assignmentId: 'a-ps-blk',
        status: 'blocked',
        data: { summary: 'blocked' },
      })

      // 12. person/failed with retryAt
      insertTicketRow(db, { id: 'ps-failed' })
      insertAssignmentRow(db, { id: 'a-ps-fail', ticketId: 'ps-failed', status: 'ended' })
      insertReportRow(db, {
        ticketId: 'ps-failed',
        assignmentId: 'a-ps-fail',
        status: 'failed',
        data: { summary: 'boom' },
      })
      db.prepare('INSERT INTO effect (kind, payload, next_at, done) VALUES (?, ?, ?, 0)').run(
        'retry',
        JSON.stringify({ ticketId: 'ps-failed', after: 'a-ps-fail' }),
        now + 10_000,
      )

      // 13. idle with statusReason = backlog
      insertTicketRow(db, { id: 'ps-backlog' })
      setState(db, 'ticket_backlog:ps-backlog', '1')

      // 14. idle with statusReason = waiting_deps
      insertTicketRow(db, { id: 'ps-waiting-deps' })
      db.prepare(
        'INSERT INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, 1000)',
      ).run('ps-waiting-deps', 'ps-working')

      // 15. idle plain with retryAt = 0 (edge case: falsy numeric timestamp)
      insertTicketRow(db, { id: 'ps-idle-retry-zero' })
      insertAssignmentRow(db, {
        id: 'a-ps-idle-retry-zero',
        ticketId: 'ps-idle-retry-zero',
        status: 'ended',
      })
      db.prepare('INSERT INTO effect (kind, payload, next_at, done) VALUES (?, ?, ?, 0)').run(
        'retry',
        JSON.stringify({ ticketId: 'ps-idle-retry-zero', after: 'a-ps-idle-retry-zero' }),
        0,
      )

      // 16. idle plain without retry
      insertTicketRow(db, { id: 'ps-idle-plain' })
      insertAssignmentRow(db, {
        id: 'a-ps-idle-plain',
        ticketId: 'ps-idle-plain',
        status: 'ended',
      })
    })

    // Nonexistent ticket returns undefined
    assert.equal(ticketPollState(c, 'no-such-ticket'), undefined)
    assert.equal(ticket(c, 'no-such-ticket'), undefined)

    // Exact field parity across every seeded ticket
    const ids = listTicketInspectRowsByLifecycle(db, 'all').map((r) => r.id)
    assert.equal(ids.length, 16)
    for (const id of ids) {
      const full = ticket(c, id)!
      const poll = ticketPollState(c, id)!
      assert.deepStrictEqual(poll, {
        id: full.id,
        phase: full.phase,
        ...(full.statusReason !== undefined ? { statusReason: full.statusReason } : {}),
        ...(full.retryAt !== undefined ? { retryAt: full.retryAt } : {}),
        ended: full.ended,
        archived: full.archived,
      })
    }

    // Spot-check expected statusReason values
    assert.equal(ticketPollState(c, 'ps-handback')?.statusReason, 'handback_routing')
    assert.equal(ticketPollState(c, 'ps-stopped')?.statusReason, 'stopped')
    assert.equal(ticketPollState(c, 'ps-question')?.statusReason, 'pending_question')
    assert.equal(ticketPollState(c, 'ps-approval')?.statusReason, 'pending_approval')
    assert.equal(ticketPollState(c, 'ps-backlog')?.statusReason, 'backlog')
    assert.equal(ticketPollState(c, 'ps-waiting-deps')?.statusReason, 'waiting_deps')
    assert.equal(ticketPollState(c, 'ps-ended')?.statusReason, undefined)
    assert.equal(ticketPollState(c, 'ps-ended')?.retryAt, undefined)
    assert.equal(ticketPollState(c, 'ps-archived')?.statusReason, undefined)
    assert.equal(ticketPollState(c, 'ps-archived')?.retryAt, undefined)

    // Ended/archived tickets must not query effect or ticket_dep tables
    for (const terminalId of ['ps-ended', 'ps-archived']) {
      const run = countPrepares(db, () => ticketPollState(c, terminalId))
      assert.equal(run.queries, 1, `Expected 1 query for ${terminalId}, got ${run.queries}`)
      for (const sql of run.sqls) {
        assert.doesNotMatch(sql, /\beffect\b/i)
        assert.doesNotMatch(sql, /\bticket_dep\b/i)
      }
    }
  } finally {
    db.close()
  }
})

test('ticketPollState() and /api/v1/updates stay bounded and faster than full ticket() at 5,000 assignments', async () => {
  const db = openStore(':memory:')
  try {
    const now = 5_000_000
    const ticketCount = 100
    const assignmentsPerTicket = 50 // 5,000 assignments total

    tx(db, () => {
      for (let t = 0; t < ticketCount; t++) {
        const ticketId = `T-${String(t + 1).padStart(4, '0')}`
        insertTicketRow(db, { id: ticketId, createdAt: 10_000 + t * 100 })
        for (let a = 0; a < assignmentsPerTicket; a++) {
          const assignId = `A-${ticketId}-${a}`
          const isTargetRunning = t === 0 && a === assignmentsPerTicket - 1
          insertAssignmentRow(db, {
            id: assignId,
            ticketId,
            status: isTargetRunning ? 'running' : 'ended',
            sessionRef: `sess-${ticketId}-${a % 5}`,
            createdAt: 20_000 + t * 100 + a,
          })
        }
        db.prepare(
          'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
        ).run(
          30_000 + t,
          'assignment.ended',
          ticketId,
          `A-${ticketId}-0`,
          JSON.stringify({
            durationMs: 1_000,
            usage: { inputTokens: 100, outputTokens: 50, costUsd: 0.01, cumulative: true },
          }),
        )
      }

      // Add a trigger decision pointing to T-0002 (idle, no pending retry) and a retry on T-0003 (idle, pending retry)
      db.prepare(
        'INSERT INTO trigger (id, thread_id, data, disposition, received_at) VALUES (?, ?, ?, ?, ?)',
      ).run('tr-to-t2', 'cli:T-0002', '{}', 'accepted', 10_000)
      db.prepare(
        `INSERT INTO decision (trigger_id, thread_id, strength, basis, decision, ticket_id, policy_version, candidate, at)
         VALUES ('tr-to-t2', 'cli:T-0002', 'explicit', 'rule', 'accept', 'T-0002', 'v1', '{}', 10001)`,
      ).run()
      db.prepare('INSERT INTO effect (kind, payload, next_at, done) VALUES (?, ?, ?, 0)').run(
        'retry',
        JSON.stringify({ ticketId: 'T-0003', after: 'A-T-0003-49' }),
        now + 15_000,
      )
    })

    const c = { db, now: () => now, projects: [] }
    const targetId = 'T-0001'

    // Compare query counts for ticketPollState vs full ticket()
    const fullCount = countPrepares(db, () => ticket(c, targetId))
    const pollCount = countPrepares(db, () => ticketPollState(c, targetId))

    assert.ok(
      pollCount.queries < fullCount.queries,
      `Expected ticketPollState queries (${pollCount.queries}) < ticket queries (${fullCount.queries})`,
    )
    assert.ok(
      pollCount.queries <= 12,
      `Expected bounded ticketPollState queries <= 12, got ${pollCount.queries}`,
    )
    for (const sql of pollCount.sqls) {
      assert.doesNotMatch(sql, /\bactivity\b/i, `unexpected activity query: ${sql}`)
      assert.doesNotMatch(sql, /\battention_snooze\b/i, `unexpected snooze query: ${sql}`)
      assert.doesNotMatch(sql, /assignment\.ended/i, `unexpected usage query: ${sql}`)
      assert.doesNotMatch(sql, /ticket_title/i, `unexpected title query: ${sql}`)
    }

    // Warm up and measure before-and-after latency at 5,000 assignments:
    for (let i = 0; i < 3; i++) {
      ticket(c, targetId)
      ticketPollState(c, targetId)
    }

    const iterations = 15

    // Full ticket() vs lightweight ticketPollState()
    const t0Full = performance.now()
    for (let i = 0; i < iterations; i++) ticket(c, targetId)
    const fullMs = (performance.now() - t0Full) / iterations

    const t0Poll = performance.now()
    for (let i = 0; i < iterations; i++) ticketPollState(c, targetId)
    const pollMs = (performance.now() - t0Poll) / iterations

    assert.ok(
      pollMs < fullMs,
      `Expected ticketPollState (${pollMs.toFixed(3)} ms) < ticket (${fullMs.toFixed(3)} ms)`,
    )

    // Verify conversationRoutes.updates uses ticketPollState (never inspect.ticket), preserves settled semantics, and keeps why(ref) fallback
    const insp = inspector(c)
    let fullTicketCalls = 0
    const deps = {
      queries: createClientApiQueries(
        db,
        () => [],
        () => now,
      ),
      inspect: {
        ...insp,
        ticket: (id: string) => {
          fullTicketCalls++
          return insp.ticket(id)
        },
      },
    } as unknown as ClientApiDeps
    const user = { login: 'alice', admin: true, scope: 'full' as const }

    // Direct ticket ID (working -> settled: false)
    const workingRes = (await conversationRoutes.updates.run(deps, user, {
      ref: 'T-0001',
      after: 0,
      waitMs: 0,
    })) as Record<string, unknown>
    assert.equal(workingRes.ticketId, 'T-0001')
    assert.equal(workingRes.phase, 'working')
    assert.equal(workingRes.settled, false)

    // Trigger ID fallback via why(ref) (idle without retry -> settled: true)
    const fallbackRes = (await conversationRoutes.updates.run(deps, user, {
      ref: 'tr-to-t2',
      after: 0,
      waitMs: 0,
    })) as Record<string, unknown>
    assert.equal(fallbackRes.ticketId, 'T-0002')
    assert.equal(fallbackRes.phase, 'idle')
    assert.equal(fallbackRes.settled, true)

    // Idle ticket WITH pending retry -> settled: false, retryAt present
    const retryRes = (await conversationRoutes.updates.run(deps, user, {
      ref: 'T-0003',
      after: 0,
      waitMs: 0,
    })) as Record<string, unknown>
    assert.equal(retryRes.ticketId, 'T-0003')
    assert.equal(retryRes.phase, 'idle')
    assert.equal(retryRes.retryAt, now + 15_000)
    assert.equal(retryRes.settled, false)

    assert.equal(fullTicketCalls, 0, 'updates route must not call inspect.ticket()')
  } finally {
    db.close()
  }
})

test('listTicketInspectRowsByLifecycle, inspect.tickets, and POST /api/v1/tickets exclude archived by default and support includeArchived, ticketIds, and initiator scoping', async () => {
  const db = openStore(':memory:')
  try {
    const now = 3_000_000
    insertTicketRow(db, {
      id: 'T-ACT-ALICE',
      placement: { source: 'gui', initiator: 'alice' },
      createdAt: 1_000,
    })
    insertTicketRow(db, {
      id: 'T-END-ALICE',
      placement: { source: 'gui', initiator: 'alice' },
      ended: { reason: 'done' },
      createdAt: 2_000,
    })
    insertTicketRow(db, {
      id: 'T-ARC-ALICE',
      placement: { source: 'gui', initiator: 'alice' },
      ended: { reason: 'done' },
      archived: { by: 'alice', at: 2_500, reason: 'old' },
      createdAt: 3_000,
    })
    insertTicketRow(db, {
      id: 'T-ACT-BOB',
      placement: { source: 'gui', initiator: 'bob' },
      createdAt: 4_000,
    })
    insertTicketRow(db, {
      id: 'T-ARC-BOB',
      placement: { source: 'gui', initiator: 'bob' },
      ended: { reason: 'done' },
      archived: { by: 'bob', at: 4_500, reason: 'old' },
      createdAt: 5_000,
    })

    // Regression check: non_archived listTicketInspectRowsByLifecycle MUST filter WHERE archived IS NULL in SQL.
    const defaultRowRun = countPrepares(db, () =>
      listTicketInspectRowsByLifecycle(db, 'non_archived'),
    )
    assert.ok(
      defaultRowRun.sqls.some((s) => /WHERE\s+archived\s+IS\s+NULL/i.test(s)),
      `Expected listTicketInspectRowsByLifecycle SQL to contain WHERE archived IS NULL, got: ${defaultRowRun.sqls.join(' | ')}`,
    )
    assert.deepEqual(
      defaultRowRun.result.map((r) => r.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ACT-BOB'],
    )

    // scope 'all' returns all rows in created_at, id order.
    const allRows = listTicketInspectRowsByLifecycle(db, 'all')
    assert.deepEqual(
      allRows.map((r) => r.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ARC-ALICE', 'T-ACT-BOB', 'T-ARC-BOB'],
    )

    const insp = inspector({ db, now: () => now, projects: [] })

    // Default inspect.tickets() omits archived rows and scopes preload queries with IN (...).
    const defaultInspectRun = countPrepares(db, () => insp.tickets())
    assert.deepEqual(
      defaultInspectRun.result.map((t) => t.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ACT-BOB'],
    )
    assert.ok(
      defaultInspectRun.sqls.some((s) => /ticket_id\s+IN\s*\(/i.test(s)),
      'Expected preload queries to be scoped by returned non-archived ticket IDs',
    )

    // includeArchived: true returns both non-archived and archived in created_at, id order.
    assert.deepEqual(
      insp.tickets({ includeArchived: true }).map((t) => t.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ARC-ALICE', 'T-ACT-BOB', 'T-ARC-BOB'],
    )

    // ticketIds returns only requested tickets, including archived ones when explicitly requested.
    assert.deepEqual(
      insp.tickets({ ticketIds: ['T-ARC-ALICE', 'T-ACT-BOB'] }).map((t) => t.id),
      ['T-ARC-ALICE', 'T-ACT-BOB'],
    )
    assert.deepEqual(insp.tickets({ ticketIds: [] }), [])

    // Initiator scoping applies to default, includeArchived, and ticketIds.
    assert.deepEqual(
      insp.tickets({ initiator: 'alice' }).map((t) => t.id),
      ['T-ACT-ALICE', 'T-END-ALICE'],
    )
    assert.deepEqual(
      insp.tickets({ initiator: 'alice', includeArchived: true }).map((t) => t.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ARC-ALICE'],
    )
    assert.deepEqual(
      insp
        .tickets({ initiator: 'alice', ticketIds: ['T-ARC-ALICE', 'T-ACT-BOB'] })
        .map((t) => t.id),
      ['T-ARC-ALICE'],
    )

    // POST /api/v1/tickets route contract tests
    const deps = { inspect: insp } as unknown as ClientApiDeps
    const admin = { login: 'admin', admin: true, scope: 'full' as const }
    const alice = { login: 'alice', admin: false, scope: 'full' as const }

    const emptyBodyRes = (await ticketRoutes.tickets.run(deps, admin, {})) as {
      tickets: { id: string }[]
    }
    assert.deepEqual(
      emptyBodyRes.tickets.map((t) => t.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ACT-BOB'],
    )

    const incArchivedRes = (await ticketRoutes.tickets.run(deps, admin, {
      includeArchived: true,
    })) as { tickets: { id: string }[] }
    assert.deepEqual(
      incArchivedRes.tickets.map((t) => t.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ARC-ALICE', 'T-ACT-BOB', 'T-ARC-BOB'],
    )

    const byIdRes = (await ticketRoutes.tickets.run(deps, admin, {
      ticketIds: ['T-ARC-BOB'],
    })) as { tickets: { id: string }[] }
    assert.deepEqual(
      byIdRes.tickets.map((t) => t.id),
      ['T-ARC-BOB'],
    )

    const aliceByIdRes = (await ticketRoutes.tickets.run(deps, alice, {
      ticketIds: ['T-ARC-ALICE', 'T-ARC-BOB'],
    })) as { tickets: { id: string }[] }
    assert.deepEqual(
      aliceByIdRes.tickets.map((t) => t.id),
      ['T-ARC-ALICE'],
    )

    const badIds = (await ticketRoutes.tickets.run(deps, admin, {
      ticketIds: 'T-ACT-ALICE',
    })) as { status: number; body: { error: string } }
    assert.equal(badIds.status, 400)

    const badElement = (await ticketRoutes.tickets.run(deps, admin, {
      ticketIds: [123],
    })) as { status: number; body: { error: string } }
    assert.equal(badElement.status, 400)

    const nullIdsRes = (await ticketRoutes.tickets.run(deps, admin, {
      ticketIds: null,
    })) as { tickets: { id: string }[] }
    assert.deepEqual(
      nullIdsRes.tickets.map((t) => t.id),
      ['T-ACT-ALICE', 'T-END-ALICE', 'T-ACT-BOB'],
    )

    const tooManyIds = (await ticketRoutes.tickets.run(deps, admin, {
      ticketIds: Array.from({ length: 501 }, (_, i) => `T-${i}`),
    })) as { status: number; error: string }
    assert.equal(tooManyIds.status, 400)

    const badIncludeArchived = (await ticketRoutes.tickets.run(deps, admin, {
      includeArchived: 'yes',
    })) as { status: number; error: string }
    assert.equal(badIncludeArchived.status, 400)
  } finally {
    db.close()
  }
})

test('tickets() scopes fallback input lookups to untitled tickets and preserves parity for duplicate created_at tie-breaking and multi-assignment started histories', () => {
  const db = openStore(':memory:')
  try {
    const now = 6_000_000
    tx(db, () => {
      // 1. Titled ticket with duplicate created_at assignments (tie-break on rowid DESC)
      insertTicketRow(db, { id: 'T-titled', shortName: 'titled', createdAt: 1_000 })
      setState(db, 'ticket_title:T-titled', 'Explicit Saved Title')
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        'T-titled',
        'tr-titled',
        JSON.stringify({ title: 'Should Not Be Used', text: 'body' }),
      )
      insertAssignmentRow(db, {
        id: 'A-tie-1',
        ticketId: 'T-titled',
        status: 'ended',
        role: 'work',
        createdAt: 5_000,
      })
      insertAssignmentRow(db, {
        id: 'A-tie-2',
        ticketId: 'T-titled',
        status: 'running',
        role: 'review',
        createdAt: 5_000,
      })
      // Multi-assignment assignment.started history: work -> review -> null assignee (ignored)
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        5_001,
        'assignment.started',
        'T-titled',
        'A-tie-1',
        JSON.stringify({ assignee: { profile: 'claude-work', agent: 'claude-code' } }),
      )
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        5_002,
        'assignment.started',
        'T-titled',
        'A-tie-2',
        JSON.stringify({ assignee: { profile: 'codex-review', agent: 'codex' } }),
      )
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(5_003, 'assignment.started', 'T-titled', 'A-tie-2', JSON.stringify({}))

      // 2. Untitled ticket with multiple inputs (first input wins) and orphaned latest assignment.started
      insertTicketRow(db, { id: 'T-untitled', shortName: 'untitled', createdAt: 2_000 })
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        'T-untitled',
        'tr-u-1',
        JSON.stringify({ title: 'First Input Title', text: 'first body' }),
      )
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        'T-untitled',
        'tr-u-2',
        JSON.stringify({ title: 'Second Input Title', text: 'second body' }),
      )
      insertAssignmentRow(db, {
        id: 'A-u-valid',
        ticketId: 'T-untitled',
        status: 'ended',
        role: 'work',
        createdAt: 6_000,
      })
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        6_001,
        'assignment.started',
        'T-untitled',
        'A-u-valid',
        JSON.stringify({ assignee: { profile: 'valid-profile', agent: 'claude-code' } }),
      )
      // Newer assignment.started referencing a missing assignment row: must fall back to A-u-valid
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        6_002,
        'assignment.started',
        'T-untitled',
        'A-missing-row',
        JSON.stringify({ assignee: { profile: 'orphan-profile', agent: 'codex' } }),
      )

      // 3. Titled ticket with ONLY an orphaned assignment.started row (must omit worker)
      insertTicketRow(db, { id: 'T-orphan-only', shortName: 'orphan', createdAt: 3_000 })
      setState(db, 'ticket_title:T-orphan-only', 'Orphan Only Title')
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        7_001,
        'assignment.started',
        'T-orphan-only',
        'A-does-not-exist',
        JSON.stringify({ assignee: { profile: 'ghost', agent: 'codex' } }),
      )
    })

    const c = { db, now: () => now, roles: [], projects: [] }

    // Verify tickets(c) scopes the input query strictly to the 1 untitled ticket (T-untitled)
    const run = countPrepares(db, () => tickets(c))
    const inputSqls = run.sqls.filter((s) => /\bFROM\s+input\b/i.test(s))
    assert.equal(
      inputSqls.length,
      1,
      `expected 1 scoped input query, got: ${inputSqls.join(' ; ')}`,
    )
    assert.match(
      inputSqls[0]!,
      /WHERE\s+ticket_id\s+IN\s*\(\?\)/i,
      `expected input query scoped to single untitled ticket, got: ${inputSqls[0]}`,
    )

    // Exact parity between batch tickets(c) and single-ticket ticket(c, id)
    const allIds = ['T-titled', 'T-untitled', 'T-orphan-only']
    const singleViews = allIds.map((id) => ticket(c, id)!)
    assert.deepStrictEqual(run.result, singleViews)
    assert.equal(run.result[0]!.title, 'Explicit Saved Title')
    assert.equal(run.result[1]!.title, 'First Input Title')
    assert.equal(run.result[2]!.title, 'Orphan Only Title')

    // Duplicate created_at tie-breaking parity (unscoped and scoped vs single-ticket)
    const unscopedLatest = listLatestAssignmentSummariesByTicket(db)
    const scopedLatest = listLatestAssignmentSummariesByTicket(db, allIds)
    assert.equal(unscopedLatest.get('T-titled')?.id, 'A-tie-2')
    assert.equal(scopedLatest.get('T-titled')?.id, 'A-tie-2')
    for (const id of allIds) {
      assert.deepStrictEqual(unscopedLatest.get(id), getLatestAssignmentSummary(db, id))
      assert.deepStrictEqual(scopedLatest.get(id), getLatestAssignmentSummary(db, id))
    }

    // Multi-assignment & orphaned assignment.started parity (unscoped and scoped vs single-ticket)
    const unscopedAssignees = listLatestStartedAssigneesByTicket(db)
    const scopedAssignees = listLatestStartedAssigneesByTicket(db, allIds)
    assert.equal(unscopedAssignees.get('T-titled')?.kind, 'review')
    assert.equal(
      JSON.parse(unscopedAssignees.get('T-untitled')!.assigneeJson).profile,
      'valid-profile',
    )
    assert.equal(unscopedAssignees.has('T-orphan-only'), false)
    for (const id of allIds) {
      assert.deepStrictEqual(unscopedAssignees.get(id), getLatestStartedAssignee(db, id))
      assert.deepStrictEqual(scopedAssignees.get(id), getLatestStartedAssignee(db, id))
    }
  } finally {
    db.close()
  }
})

test('tickets(opts) pre-hydration filtering matches reference full-hydration filtering across initiator, phase, project/scope, search, and limit', () => {
  const db = openStore(':memory:')
  try {
    const now = 7_000_000
    const projects = [
      { id: 'proj-alpha', name: 'alpha', kind: 'local' as const, path: '/tmp/alpha' },
      { id: 'proj-beta', name: 'beta', kind: 'local' as const, path: '/tmp/beta' },
    ]
    tx(db, () => {
      // 1. Live working ticket matched via projectId -> resolved name 'alpha', explicit title
      insertTicketRow(db, {
        id: 'T-EQ-1',
        shortName: 'alpha-work',
        createdAt: 1_000,
        placement: { initiator: 'alice', projectId: 'proj-alpha', role: 'coder' },
      })
      setState(db, 'ticket_title:T-EQ-1', 'Implement Alpha Cache')
      insertAssignmentRow(db, { id: 'A-EQ-1', ticketId: 'T-EQ-1', status: 'running' })

      // 2. Live person/review ticket matched via inferred repoScopeFromUrl, fallback input title
      insertTicketRow(db, {
        id: 'T-EQ-2',
        shortName: 'repo-scope-task',
        createdAt: 2_000,
        placement: { initiator: 'alice' },
        follows: [
          {
            threadId: 'gh:1',
            url: 'https://github.com/acme/widgets/issues/42',
            closed: false,
          },
        ],
      })
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        'T-EQ-2',
        'tr-eq-2',
        JSON.stringify({ text: '@superagent Fix widget pagination bug' }),
      )
      insertAssignmentRow(db, { id: 'A-EQ-2', ticketId: 'T-EQ-2', status: 'ended' })
      insertReportRow(db, { ticketId: 'T-EQ-2', assignmentId: 'A-EQ-2', status: 'ready' })

      // 3. Live idle (backlog) ticket for bob, explicit scope override, fallback shortName title
      insertTicketRow(db, {
        id: 'T-EQ-3',
        shortName: 'cleanup-stale_jobs',
        createdAt: 3_000,
        placement: { initiator: 'bob', project: 'beta', scope: 'custom/scope' },
      })
      setState(db, 'ticket_backlog:T-EQ-3', '1')

      // 4. Ended ticket for alice on beta with explicit empty title
      insertTicketRow(db, {
        id: 'T-EQ-4',
        shortName: 'ended-beta',
        createdAt: 4_000,
        ended: { reason: 'done' },
        placement: { initiator: 'alice', project: 'beta' },
      })
      setState(db, 'ticket_title:T-EQ-4', '')
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        'T-EQ-4',
        'tr-eq-4',
        JSON.stringify({ title: 'Should Not Match Empty Explicit Title' }),
      )

      // 5. Archived ticket for alice on alpha with fallback input title
      insertTicketRow(db, {
        id: 'T-EQ-5',
        shortName: 'archived-alpha',
        createdAt: 5_000,
        ended: { reason: 'done' },
        archived: { by: 'alice', at: 5_500 },
        placement: { initiator: 'alice', project: 'alpha' },
      })
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        'T-EQ-5',
        'tr-eq-5',
        JSON.stringify({ title: 'Archived Alpha Migration' }),
      )

      // 6. Live person/answer ticket for bob on alpha
      insertTicketRow(db, {
        id: 'T-EQ-6',
        shortName: 'bob-question',
        createdAt: 6_000,
        placement: { initiator: 'bob', projectId: 'proj-alpha' },
      })
      setState(db, 'ticket_stopped:T-EQ-6', JSON.stringify({ reason: 'paused' }))
      setState(db, 'ticket_title:T-EQ-6', 'Waiting For Clarification')
    })

    const insp = inspector({ db, now: () => now, projects })
    const allHydrated = insp.tickets({ includeArchived: true })

    // Reference implementation: post-hydration filter over full TicketView list
    const referenceFilter = (opts: Parameters<typeof insp.tickets>[0] = {}) => {
      const requestedPhases = opts.phase?.trim()
        ? new Set(
            opts.phase
              .split(',')
              .map((p) => p.trim())
              .filter(Boolean),
          )
        : undefined
      let list =
        opts.ticketIds !== undefined
          ? [...new Set(opts.ticketIds.filter(Boolean))]
              .map((id) => allHydrated.find((t) => t.id === id))
              .filter((t): t is NonNullable<typeof t> => t !== undefined)
          : allHydrated.filter(
              (t) =>
                opts.includeArchived === true ||
                Boolean(requestedPhases?.has('archived')) ||
                t.phase !== 'archived',
            )
      if (opts.initiator !== undefined) {
        const target = opts.initiator.trim()
        list = target
          ? list.filter((t) => {
              const raw = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(t.id) as {
                placement: string | null
              }
              const parsed = raw.placement
                ? (JSON.parse(raw.placement) as { initiator?: string })
                : undefined
              return parsed?.initiator?.trim() === target
            })
          : []
      }
      if (requestedPhases && requestedPhases.size > 0) {
        list = list.filter((t) => requestedPhases.has(t.phase))
      }
      if (opts.project?.trim()) {
        const target = opts.project.trim().toLowerCase()
        list = list.filter(
          (t) =>
            t.project?.toLowerCase() === target ||
            t.projectId?.toLowerCase() === target ||
            t.scope?.toLowerCase() === target,
        )
      }
      if (opts.search?.trim()) {
        const q = opts.search.trim().toLowerCase()
        list = list.filter(
          (t) =>
            t.id.toLowerCase().includes(q) ||
            (t.title?.toLowerCase().includes(q) ?? false) ||
            t.shortName.toLowerCase().includes(q),
        )
      }
      if (opts.limit !== undefined) {
        list = opts.limit > 0 ? list.slice(0, opts.limit) : []
      }
      return list
    }

    const cases: Parameters<typeof insp.tickets>[0][] = [
      {},
      { includeArchived: true },
      { initiator: 'alice' },
      { initiator: 'alice', includeArchived: true },
      { initiator: '   ' },
      { phase: 'working' },
      { phase: 'working,person/review' },
      { phase: 'ended' },
      { phase: 'archived' },
      { phase: 'ended,archived' },
      { phase: 'working,archived' },
      { phase: 'nonexistent-phase' },
      { project: 'alpha' },
      { project: 'PROJ-ALPHA', includeArchived: true },
      { project: 'acme/widgets' },
      { project: 'custom/scope' },
      { search: 'widget pagination' },
      { search: 'cleanup stale jobs' },
      { search: 'T-EQ-1' },
      { search: 'Should Not Match' },
      { search: 'migration', includeArchived: true },
      { project: 'alpha', includeArchived: true, limit: 1 },
      { search: 'alpha', includeArchived: true, limit: 1 },
      { initiator: 'alice', phase: 'working,person/review,archived', search: 'eq', limit: 2 },
      { ticketIds: ['T-EQ-5', 'T-EQ-2', 'T-EQ-1'], project: 'alpha' },
      { ticketIds: ['T-EQ-5', 'T-EQ-2', 'T-EQ-1'], phase: 'archived,working', limit: 1 },
      { limit: 0 },
      { limit: -5 },
    ]

    for (const opts of cases) {
      assert.deepStrictEqual(
        insp.tickets(opts),
        referenceFilter(opts),
        `Mismatch for opts=${JSON.stringify(opts)}`,
      )
    }
  } finally {
    db.close()
  }
})

test('tickets({ phase: "working", limit: 10 }) and tickets({ project: "project-0", limit: 10 }) scope aggregation queries to matched IDs instead of scanning archived history', () => {
  const db = openStore(':memory:')
  try {
    const now = 8_000_000
    const projects = Array.from({ length: 10 }, (_, i) => ({
      id: `proj-${i}`,
      name: `project-${i}`,
      kind: 'local' as const,
      path: `/tmp/project-${i}`,
    }))
    tx(db, () => {
      for (let i = 0; i < 120; i++) {
        const id = `T-REG-${String(i + 1).padStart(4, '0')}`
        const isLive = i < 20
        const isArchived = i >= 20
        insertTicketRow(db, {
          id,
          shortName: `task-${i + 1}`,
          createdAt: 10_000 + i * 10,
          ended: isArchived ? { reason: 'done' } : null,
          archived: isArchived ? { by: 'alice', at: 20_000 + i } : null,
          placement: { initiator: 'alice', project: `project-${i % 10}` },
        })
        setState(db, `ticket_title:${id}`, `Title ${id}`)
        const aid = `A-${id}`
        insertAssignmentRow(db, {
          id: aid,
          ticketId: id,
          status: isLive && i < 15 ? 'running' : 'ended',
          createdAt: 10_005 + i * 10,
        })
        db.prepare(
          'INSERT INTO activity (ticket_id, assignment_id, kind, text, at) VALUES (?, ?, ?, ?, ?)',
        ).run(id, aid, 'text', `step ${id}`, 10_006 + i * 10)
      }
    })

    const insp = inspector({ db, now: () => now, projects })

    // 1. phase: 'working', limit: 10 (even with includeArchived: true)
    const workingRun = countPrepares(db, () =>
      insp.tickets({ includeArchived: true, phase: 'working', limit: 10 }),
    )
    assert.equal(workingRun.result.length, 10)
    assert.ok(workingRun.result.every((t) => t.phase === 'working'))
    // Ticket query must be lifecycle-scoped to live rows
    assert.ok(
      workingRun.sqls.some((s) => /FROM ticket WHERE ended IS NULL AND archived IS NULL/i.test(s)),
      `expected lifecycle-scoped live ticket query, got: ${workingRun.sqls.join(' ; ')}`,
    )
    // hub_state must use getStatesByKeys (IN (...)), never full-table prefix scan (LIKE)
    assert.ok(
      !workingRun.sqls.some((s) => /FROM hub_state WHERE key LIKE/i.test(s)),
      `expected scoped hub_state key lookup instead of LIKE prefix scan`,
    )
    // activity and non-watermark journal aggregations must be scoped with ticket_id IN (...),
    // while usage aggregation uses the incremental assignment.ended watermark query (j.seq > ?).
    const activityTableSqls = workingRun.sqls.filter((s) => /\b(?:FROM|JOIN)\s+activity\b/i.test(s))
    assert.ok(activityTableSqls.length > 0, 'expected queries on activity')
    assert.ok(
      activityTableSqls.every((s) => /ticket_id\s+IN\s*\(/i.test(s)),
      `expected all activity queries to be scoped by ticket_id IN (...), got: ${activityTableSqls.join(' ; ')}`,
    )
    const journalTableSqls = workingRun.sqls.filter((s) => /\bFROM\s+journal\b/i.test(s))
    assert.ok(journalTableSqls.length > 0, 'expected queries on journal')
    assert.ok(
      journalTableSqls.every(
        (s) =>
          /ticket_id\s+IN\s*\(/i.test(s) ||
          (/kind\s*=\s*'assignment\.ended'/i.test(s) && /j\.seq\s*>\s*\?/i.test(s)),
      ),
      `expected all journal queries to be scoped by ticket_id IN (...) or incremental assignment.ended watermark (j.seq > ?), got: ${journalTableSqls.join(' ; ')}`,
    )

    // 2. project: 'project-0', limit: 10 (with includeArchived: true)
    const projectRun = countPrepares(db, () =>
      insp.tickets({ includeArchived: true, project: 'project-0', limit: 10 }),
    )
    assert.equal(projectRun.result.length, 10)
    assert.ok(projectRun.result.every((t) => t.project === 'project-0'))
    assert.ok(
      !projectRun.sqls.some((s) => /FROM hub_state WHERE key LIKE/i.test(s)),
      `expected scoped hub_state lookup for project filter`,
    )
    const activitySqls = projectRun.sqls.filter((s) => /\b(?:FROM|JOIN)\s+activity\b/i.test(s))
    assert.ok(
      activitySqls.length > 0 && activitySqls.every((s) => /ticket_id\s+IN\s*\(/i.test(s)),
      `expected scoped activity query for project filter, got: ${activitySqls.join(' ; ')}`,
    )
  } finally {
    db.close()
  }
})

test('ticketPhaseCounts() matches legacy hub.ts loop counts and skips hydrating archived/ended tickets', () => {
  const db = openStore(':memory:')
  try {
    const now = 9_000_000
    tx(db, () => {
      seedDiverseTickets(db, 100, now)
    })

    const insp = inspector({ db, now: () => now })
    const allTickets = insp.tickets({ includeArchived: true })
    const legacyCounts = (list: typeof allTickets) => {
      const working = list.filter(
        (t) => t.phase === 'working' || t.phase === 'working/queued',
      ).length
      const needsPerson = list.filter((t) => t.phase.startsWith('person/')).length
      const idle = list.filter((t) => t.phase === 'idle').length
      const ended = list.filter((t) => t.phase === 'ended').length
      const archived = list.filter((t) => t.phase === 'archived').length
      return {
        total: list.length,
        open: list.length - ended - archived,
        working,
        needsPerson,
        idle,
        ended,
        archived,
      }
    }

    // Unscoped counts match legacy loop and avoid activity/journal/usage/input hydration queries
    const run = countPrepares(db, () => insp.ticketPhaseCounts())
    assert.deepStrictEqual(run.result, legacyCounts(allTickets))
    assert.ok(
      !run.sqls.some((s) => /\bFROM\s+(activity|journal|input)\b/i.test(s)),
      `ticketPhaseCounts() must not hydrate activity/journal/input tables, got: ${run.sqls.join(' ; ')}`,
    )
    assert.ok(
      !run.sqls.some((s) => /FROM hub_state WHERE key LIKE/i.test(s)),
      `ticketPhaseCounts() must use scoped hub_state key lookups`,
    )

    // Initiator-scoped counts match legacy filtered loop
    const aliceTickets = insp.tickets({ includeArchived: true, initiator: 'alice' })
    assert.deepStrictEqual(
      insp.ticketPhaseCounts({ initiator: 'alice' }),
      legacyCounts(aliceTickets),
    )

    const bobTickets = insp.tickets({ includeArchived: true, initiator: 'bob' })
    assert.deepStrictEqual(insp.ticketPhaseCounts({ initiator: 'bob' }), legacyCounts(bobTickets))

    assert.deepStrictEqual(insp.ticketPhaseCounts({ initiator: '   ' }), {
      total: 0,
      open: 0,
      working: 0,
      needsPerson: 0,
      idle: 0,
      ended: 0,
      archived: 0,
    })
  } finally {
    db.close()
  }
})

test('default inspect.tickets() executes zero dynamic IN queries over hub_state, ticket_summary, or journal and stays within 11 SQLite queries', () => {
  const db = openStore(':memory:')
  try {
    const now = 10_000_000
    const projects = Array.from({ length: 20 }, (_, i) => ({
      id: `proj-${i}`,
      name: `project-${i}`,
      kind: 'local' as const,
      path: `/tmp/project-${i}`,
    }))
    tx(db, () => {
      for (let i = 0; i < 300; i++) {
        const id = `T-BOARD-${String(i + 1).padStart(4, '0')}`
        const isLive = i < 40
        const isEnded = i >= 40 && i < 80
        const isArchived = i >= 80
        const createdAt = 1_000_000 + i * 100
        insertTicketRow(db, {
          id,
          shortName: `task-${i + 1}`,
          createdAt,
          ended: isEnded || isArchived ? { reason: 'done' } : null,
          archived: isArchived ? { by: 'alice', at: createdAt + 500 } : null,
          placement: {
            capability: 'default',
            dataClass: 'internal',
            initiator: 'alice',
            source: 'cli',
            project: `project-${i % 20}`,
          },
        })
        setState(db, `ticket_title:${id}`, `Title ${id}`)
        const aid = `A-${id}`
        insertAssignmentRow(db, {
          id: aid,
          ticketId: id,
          status: isLive && i % 2 === 0 ? 'running' : 'ended',
          createdAt: createdAt + 10,
        })
        insertReportRow(db, {
          ticketId: id,
          assignmentId: aid,
          status: 'ready',
          data: { summary: 'ok' },
          at: createdAt + 15,
        })
        db.prepare(
          'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
        ).run(
          createdAt + 11,
          'assignment.started',
          id,
          aid,
          JSON.stringify({ assignee: { profile: 'local-claude', agent: 'claude-code' } }),
        )
        db.prepare(
          'INSERT INTO activity (ticket_id, assignment_id, kind, text, at) VALUES (?, ?, ?, ?, ?)',
        ).run(id, aid, 'text', `step ${id}`, createdAt + 12)
      }
    })

    const c = { db, now: () => now, roles: [], projects }
    // Warm up one-time tableExists cache
    tickets(c)

    const run = countPrepares(db, () => tickets(c))
    assert.equal(run.result.length, 80)
    assert.ok(
      run.queries <= 11,
      `Expected default inspect.tickets() <= 11 queries, got ${run.queries}: ${run.sqls.join(' ; ')}`,
    )
    const forbiddenInSqls = run.sqls.filter((sql) =>
      /\b(?:FROM|JOIN)\s+(?:hub_state|ticket_summary|journal)\b[\s\S]*\bIN\s*\(/i.test(sql),
    )
    assert.deepStrictEqual(
      forbiddenInSqls,
      [],
      `Expected zero dynamic IN queries over hub_state, ticket_summary, or journal, got: ${forbiddenInSqls.join(' ; ')}`,
    )

    // Verify exact parity with single-ticket ticket(c, id) across every hydrated board row
    const singleViews = run.result.map((v) => ticket(c, v.id)!)
    assert.deepStrictEqual(run.result, singleViews)
  } finally {
    db.close()
  }
})

test('inspect.tickets() matches single-ticket ticket() across all filters and preserves missing-assignment journal fallback', () => {
  const db = openStore(':memory:')
  try {
    const now = 11_000_000
    const projects = [
      { id: 'p-alpha', name: 'alpha', kind: 'local' as const, path: '/tmp/alpha' },
      { id: 'p-beta', name: 'beta', kind: 'local' as const, path: '/tmp/beta' },
    ]
    tx(db, () => {
      insertTicketRow(db, {
        id: 'T-MISS-ASG',
        shortName: 'missing-asg',
        createdAt: 1_000,
        placement: { initiator: 'alice', projectId: 'p-alpha' },
      })
      setState(db, 'ticket_title:T-MISS-ASG', 'Missing assignment fallback')
      insertAssignmentRow(db, {
        id: 'A-VALID',
        ticketId: 'T-MISS-ASG',
        status: 'ended',
        role: 'work',
        createdAt: 1_100,
      })
      // Earlier valid assignment.started
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        1_110,
        'assignment.started',
        'T-MISS-ASG',
        'A-VALID',
        JSON.stringify({ assignee: { profile: 'valid-prof', agent: 'claude-code' } }),
      )
      // Later assignment.started referencing a missing/deleted assignment row
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        1_200,
        'assignment.started',
        'T-MISS-ASG',
        'A-DELETED',
        JSON.stringify({ assignee: { profile: 'ghost-prof', agent: 'codex' } }),
      )

      insertTicketRow(db, {
        id: 'T-BETA-RUN',
        shortName: 'beta-run',
        createdAt: 2_000,
        placement: { initiator: 'bob', project: 'beta' },
      })
      setState(db, 'ticket_title:T-BETA-RUN', 'Beta running task')
      insertAssignmentRow(db, {
        id: 'A-BETA',
        ticketId: 'T-BETA-RUN',
        status: 'running',
        role: 'review',
        createdAt: 2_100,
      })
      db.prepare(
        'INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, ?, ?, ?, ?)',
      ).run(
        2_110,
        'assignment.started',
        'T-BETA-RUN',
        'A-BETA',
        JSON.stringify({ assignee: { profile: 'beta-rev', agent: 'codex' } }),
      )

      insertTicketRow(db, {
        id: 'T-ARCH',
        shortName: 'archived-alpha',
        createdAt: 3_000,
        ended: { reason: 'done' },
        archived: { by: 'alice', at: 3_500 },
        placement: { initiator: 'alice', project: 'alpha' },
      })
      setState(db, 'ticket_title:T-ARCH', 'Archived alpha')
    })

    const c = { db, now: () => now, roles: [], projects }

    const filterCases = [
      undefined,
      { includeArchived: true },
      { phase: 'working' },
      { project: 'alpha', includeArchived: true },
      { search: 'fallback' },
      { limit: 1 },
      { ticketIds: ['T-MISS-ASG', 'T-ARCH'] },
    ]
    for (const opts of filterCases) {
      const batch = tickets(c, opts)
      const singles = batch.map((v) => ticket(c, v.id)!)
      assert.deepStrictEqual(
        batch,
        singles,
        `tickets(${JSON.stringify(opts)}) diverged from single-ticket ticket()`,
      )
    }

    // Explicitly verify the missing-assignment fallback resolved to A-VALID ('valid-prof')
    const missView = tickets(c).find((v) => v.id === 'T-MISS-ASG')
    assert.deepStrictEqual(missView?.worker, {
      profile: 'valid-prof',
      agent: 'claude-code',
      kind: 'work',
    })
    assert.equal(missView?.updatedAt, 1_200)
    assert.equal(missView?.project, 'alpha')
    assert.equal(missView?.projectId, 'p-alpha')
  } finally {
    db.close()
  }
})

test('externalIssueLinkedTickets() matches inspect.tickets({ includeArchived: false }) across live, ended, archived, fallback-title, invalid-placement, and initiator-scoped tickets', () => {
  const db = openStore(':memory:')
  try {
    const now = 10_000_000
    const ghIssue1 = {
      provider: 'github' as const,
      identifier: '#101',
      url: 'https://github.com/acme/web/issues/101',
      title: 'Fix login redirect',
    }
    const linearIssue1 = {
      provider: 'linear' as const,
      identifier: 'ENG-42',
      url: 'https://linear.app/acme/issue/ENG-42',
      title: 'Stabilize queue worker',
    }
    const ghIssue2 = {
      provider: 'github' as const,
      identifier: '#202',
      url: 'https://github.com/acme/web/issues/202',
    }

    tx(db, () => {
      // 1. Live non-role running ticket (alice, stored title)
      insertTicketRow(db, {
        id: 'T-LIVE-RUN',
        shortName: 'live-run',
        placement: { initiator: 'alice', externalIssue: ghIssue1 },
        createdAt: 1_000,
      })
      setState(db, 'ticket_title:T-LIVE-RUN', 'Stored running title')
      insertAssignmentRow(db, {
        id: 'A-LIVE-RUN',
        ticketId: 'T-LIVE-RUN',
        status: 'running',
        createdAt: 1_010,
      })

      // 2. Live role ticket with pending proposal (trimmed alice, fallback input title)
      insertTicketRow(db, {
        id: 'T-LIVE-ROLE',
        shortName: 'live-role',
        placement: { initiator: '  alice  ', role: 'coder', externalIssue: linearIssue1 },
        createdAt: 1_020,
      })
      db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
        'T-LIVE-ROLE',
        'tr-live-role',
        JSON.stringify({ title: 'Fallback role input title', text: 'Body' }),
      )
      db.prepare(
        `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at)
         VALUES (?, ?, 'alice', 'roles', 'update', 'L1', ?, ?, '{}', 'pending', ?, ?)`,
      ).run(
        'P-1',
        'tr-live-role',
        'Update policy',
        JSON.stringify({ items: [], sourceTicketId: 'T-LIVE-ROLE' }),
        1_025,
        now + 60_000,
      )

      // 3. Ended ticket (bob, fallback shortName title with no input row)
      insertTicketRow(db, {
        id: 'T-ENDED-BOB',
        shortName: 'ended-bob-task',
        placement: { initiator: 'bob', externalIssue: ghIssue2 },
        ended: { reason: 'done' },
        createdAt: 1_030,
      })

      // 4. Archived ticket with externalIssue (must be excluded)
      insertTicketRow(db, {
        id: 'T-ARCHIVED',
        shortName: 'archived-task',
        placement: { initiator: 'alice', externalIssue: ghIssue1 },
        archived: { by: 'alice', at: 1_040 },
        createdAt: 1_040,
      })

      // 5. Unlinked live ticket (must be excluded)
      insertTicketRow(db, {
        id: 'T-UNLINKED',
        shortName: 'unlinked-task',
        placement: { initiator: 'alice' },
        createdAt: 1_050,
      })

      // 6. Valid JSON placement but invalid externalIssue ref (non-https / wrong host)
      insertTicketRow(db, {
        id: 'T-BAD-EXT',
        shortName: 'bad-ext',
        placement: {
          initiator: 'alice',
          externalIssue: {
            provider: 'github',
            identifier: '#999',
            url: 'http://evil.example/acme/web/issues/999',
          },
        },
        createdAt: 1_070,
      })

      // 7. Live ticket with unmet dependency (bob, idle via unmet dep)
      insertTicketRow(db, {
        id: 'T-DEP-BLOCKED',
        shortName: 'dep-blocked',
        placement: { initiator: 'bob', externalIssue: linearIssue1 },
        createdAt: 1_080,
      })
      setState(db, 'ticket_title:T-DEP-BLOCKED', 'Waiting on dep')
      db.prepare('INSERT INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, ?)').run(
        'T-DEP-BLOCKED',
        'T-LIVE-RUN',
        1_080,
      )
    })

    const insp = inspector({ db, now: () => now })
    const expectedFromFullViews = (opts?: { initiator?: string }) =>
      insp
        .tickets({ includeArchived: false, ...(opts ?? {}) })
        .filter((t) => Boolean(t.externalIssue))
        .map((t) => ({
          ticketId: t.id,
          shortName: t.shortName,
          phase: t.phase,
          ...(t.title ? { title: t.title } : {}),
          externalIssue: t.externalIssue!,
        }))

    assert.deepStrictEqual(insp.externalIssueLinkedTickets(), expectedFromFullViews())
    assert.deepStrictEqual(
      insp.externalIssueLinkedTickets({ initiator: 'alice' }),
      expectedFromFullViews({ initiator: 'alice' }),
    )
    assert.deepStrictEqual(
      insp.externalIssueLinkedTickets({ initiator: '  alice  ' }),
      expectedFromFullViews({ initiator: 'alice' }),
    )
    assert.deepStrictEqual(
      insp.externalIssueLinkedTickets({ initiator: 'bob' }),
      expectedFromFullViews({ initiator: 'bob' }),
    )

    // Invalid placement JSON row is skipped safely by SQL json_valid() without throwing
    const expectedBeforeBadJson = insp.externalIssueLinkedTickets()
    db.prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
    ).run(
      'T-BAD-JSON',
      'bad-json',
      JSON.stringify({ triggerId: 'tr-bad-json' }),
      JSON.stringify({ source: 'cli', thread: 'cli:T-BAD-JSON' }),
      '[]',
      null,
      null,
      '{not-valid-json',
      1_090,
    )
    assert.deepStrictEqual(insp.externalIssueLinkedTickets(), expectedBeforeBadJson)

    // Whitespace-only initiator returns empty immediately with zero SQLite queries
    const blankInit = countPrepares(db, () => insp.externalIssueLinkedTickets({ initiator: '   ' }))
    assert.deepStrictEqual(blankInit.result, [])
    assert.equal(blankInit.queries, 0)

    // SQL-level initiator pushdown in listNonArchivedExternalIssueTicketRows excludes other users' rows
    const aliceRows = countPrepares(db, () =>
      listNonArchivedExternalIssueTicketRows(db, '  alice  '),
    )
    assert.equal(aliceRows.queries, 1)
    assert.match(aliceRows.sqls[0], /\$\.initiator/)
    assert.deepStrictEqual(
      aliceRows.result.map((r) => r.id),
      ['T-LIVE-RUN', 'T-LIVE-ROLE', 'T-BAD-EXT'],
    )
    const bobRows = listNonArchivedExternalIssueTicketRows(db, 'bob')
    assert.deepStrictEqual(
      bobRows.map((r) => r.id),
      ['T-ENDED-BOB', 'T-DEP-BLOCKED'],
    )
    const blankRepoRun = countPrepares(db, () => listNonArchivedExternalIssueTicketRows(db, '   '))
    assert.deepStrictEqual(blankRepoRun.result, [])
    assert.equal(blankRepoRun.queries, 0)

    // When all matched linked tickets are ended, phase preload queries are skipped completely
    const endedOnlyDb = openStore(':memory:')
    try {
      tx(endedOnlyDb, () => {
        insertTicketRow(endedOnlyDb, {
          id: 'T-END-1',
          shortName: 'end-1',
          placement: { initiator: 'alice', externalIssue: ghIssue1 },
          ended: { reason: 'done' },
          createdAt: 2_000,
        })
        setState(endedOnlyDb, 'ticket_title:T-END-1', 'Ended linked ticket')
      })
      const endedInsp = inspector({ db: endedOnlyDb, now: () => now })
      const endedRun = countPrepares(endedOnlyDb, () => endedInsp.externalIssueLinkedTickets())
      assert.equal(endedRun.result.length, 1)
      assert.equal(endedRun.result[0].phase, 'ended')
      assert.equal(endedRun.queries, 2)
      assert.ok(
        !endedRun.sqls.some((s) =>
          /\bFROM\s+(assignment|effect|report|ticket_dep|control_proposal|question)\b/i.test(s),
        ),
        `ended-only linked tickets must skip phase preload queries, got: ${endedRun.sqls.join(' ; ')}`,
      )
    } finally {
      endedOnlyDb.close()
    }
  } finally {
    db.close()
  }
})

test('buildLinkedTicketsIndex() runs 1 query for 0 linked tickets and <10 queries for 5% linked tickets without hydrating usage or todos', () => {
  const now = 11_000_000
  const seedWorkspaceDb = (totalTickets: number, linkedRatio: number): Db => {
    const db = openStore(':memory:')
    const linkedCount = Math.floor(totalTickets * linkedRatio)
    tx(db, () => {
      for (let i = 0; i < totalTickets; i++) {
        const id = `T-${String(i + 1).padStart(4, '0')}`
        const isLinked = i < linkedCount
        const isEnded = i % 5 === 0
        const placement: Record<string, unknown> = {
          capability: 'default',
          dataClass: 'internal',
          initiator: i % 2 === 0 ? 'alice' : 'bob',
          source: 'cli',
          ...(isLinked
            ? {
                externalIssue:
                  i % 2 === 0
                    ? {
                        provider: 'github',
                        identifier: `#${100 + i}`,
                        url: `https://github.com/acme/repo/issues/${100 + i}`,
                        title: `Issue #${100 + i}`,
                      }
                    : {
                        provider: 'linear',
                        identifier: `ENG-${100 + i}`,
                        url: `https://linear.app/acme/issue/ENG-${100 + i}`,
                        title: `Linear ENG-${100 + i}`,
                      },
              }
            : {}),
        }
        insertTicketRow(db, {
          id,
          shortName: `ticket-${i + 1}`,
          placement,
          ended: isEnded ? { reason: 'done' } : null,
          createdAt: 10_000 + i * 10,
        })
        if (i % 3 === 0) {
          setState(db, `ticket_title:${id}`, `Title ${id}`)
        } else {
          db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
            id,
            `tr-${id}`,
            JSON.stringify({ title: `Input ${id}`, text: `Body ${id}` }),
          )
        }
        if (!isEnded && i % 2 === 0) {
          insertAssignmentRow(db, {
            id: `A-${id}`,
            ticketId: id,
            status: i % 4 === 0 ? 'running' : 'pending',
            createdAt: 10_000 + i * 10 + 5,
          })
        }
        db.prepare(
          'INSERT INTO ticket_todo (id, ticket_id, content, status, source, sort_order, created_at, updated_at) VALUES (?, ?, ?, ?, ?, 0, ?, ?)',
        ).run(`todo-${id}`, id, 'Check item', 'pending', 'user', now, now)
        db.prepare('INSERT INTO journal (at, kind, ticket_id, data) VALUES (?, ?, ?, ?)').run(
          now,
          'ticket.created',
          id,
          '{}',
        )
      }
    })
    return db
  }

  // 1. 500 non-archived tickets, 0 linked -> exactly 1 SQLite query
  const zeroDb = seedWorkspaceDb(500, 0)
  try {
    const insp = inspector({ db: zeroDb, now: () => now })
    const deps = { inspect: insp } as unknown as ClientApiDeps
    const run = countPrepares(zeroDb, () =>
      buildLinkedTicketsIndex(deps, { login: 'alice', admin: true }),
    )
    assert.equal(
      run.queries,
      1,
      `expected 1 SQLite query when 0 tickets are linked, got ${run.queries}: ${run.sqls.join(' ; ')}`,
    )
    assert.equal(run.result.byKey.size, 0)
    assert.equal(run.result.byUrl.size, 0)
  } finally {
    zeroDb.close()
  }

  // 2. 500 non-archived tickets, 5% linked (25 linked) -> < 10 SQLite queries, no usage/todo hydration
  const linkedDb = seedWorkspaceDb(500, 0.05)
  try {
    const insp = inspector({ db: linkedDb, now: () => now })
    const deps = { inspect: insp } as unknown as ClientApiDeps
    const adminRun = countPrepares(linkedDb, () =>
      buildLinkedTicketsIndex(deps, { login: 'alice', admin: true }),
    )
    assert.ok(
      adminRun.queries < 10,
      `expected < 10 SQLite queries for 5% linked tickets, got ${adminRun.queries}: ${adminRun.sqls.join(' ; ')}`,
    )
    assert.ok(
      !adminRun.sqls.some((s) =>
        /\bFROM\s+(ticket_todo|activity|journal|snooze)\b|token_usage|cost_usd/i.test(s),
      ),
      `buildLinkedTicketsIndex must never invoke usageSummaryByTicket or countTodosByTicketIds, got: ${adminRun.sqls.join(' ; ')}`,
    )
    assert.equal(adminRun.result.byUrl.size, 25)

    // Non-admin scoping pushes initiator filter into SQL and preserves isolation
    const nonAdminRun = countPrepares(linkedDb, () =>
      buildLinkedTicketsIndex(deps, { login: 'alice', admin: false }),
    )
    assert.ok(nonAdminRun.queries < 10)
    assert.match(nonAdminRun.sqls[0], /\$\.initiator/)
    const expectedAlice = insp
      .tickets({ includeArchived: false, initiator: 'alice' })
      .filter((t) => Boolean(t.externalIssue))
    assert.equal(nonAdminRun.result.byUrl.size, expectedAlice.length)
    for (const t of expectedAlice) {
      const entries = nonAdminRun.result.byUrl.get(t.externalIssue!.url.trim().toLowerCase())
      assert.deepStrictEqual(entries, [
        {
          ticketId: t.id,
          shortName: t.shortName,
          phase: t.phase,
          ...(t.title ? { title: t.title } : {}),
        },
      ])
    }

    // Non-admin user with 0 linked tickets short-circuits in 1 SQLite query despite other users' linked rows
    const unmatchedUserRun = countPrepares(linkedDb, () =>
      buildLinkedTicketsIndex(deps, { login: 'charlie', admin: false }),
    )
    assert.equal(unmatchedUserRun.queries, 1)
    assert.match(unmatchedUserRun.sqls[0], /\$\.initiator/)
    assert.equal(unmatchedUserRun.result.byKey.size, 0)
    assert.equal(unmatchedUserRun.result.byUrl.size, 0)
  } finally {
    linkedDb.close()
  }
})
