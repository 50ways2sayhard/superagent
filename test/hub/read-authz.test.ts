import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { openStore } from '../../src/hub/store/db.ts'
import { canAccessTicket } from '../../src/hub/control/guard.ts'
import { appendConversation, readConversationPage } from '../../src/hub/store/conversation.ts'
import { insertHookRun, finishHookRun } from '../../src/hub/repos/hooks.ts'
import { insertMemoryRow, listMemoryRecords } from '../../src/hub/repos/memory.ts'
import { insertExternalWatch, listExternalWatches } from '../../src/hub/repos/watches.ts'
import { insertScheduledWakeup, listScheduledWakeups } from '../../src/hub/repos/wakeups.ts'
import { upsertPlanArtifact } from '../../src/hub/repos/plans.ts'
import { ShellHookRunner } from '../../src/adapters/hooks/runner.ts'
import { clientHub } from '../support/client-hub.ts'
import { ScriptedAgent } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

async function waitForTicketCount(
  call: (
    path: string,
    body: unknown,
    token?: string | null,
  ) => Promise<{ status: number; body: any }>,
  token: string,
  expected: number,
  timeoutMs = 5_000,
) {
  const deadline = Date.now() + timeoutMs
  for (;;) {
    const res = await call('/api/v1/tickets', {}, token)
    if (
      res.status === 200 &&
      Array.isArray(res.body?.tickets) &&
      res.body.tickets.length >= expected
    ) {
      return res.body.tickets as any[]
    }
    if (Date.now() > deadline) {
      throw new Error(`timed out waiting for ${expected} tickets, got ${res.body?.tickets?.length}`)
    }
    await new Promise((r) => setTimeout(r, 30))
  }
}

async function waitForDeliverableCount(
  call: (
    path: string,
    body: unknown,
    token?: string | null,
  ) => Promise<{ status: number; body: any }>,
  token: string,
  ticketId: string,
  timeoutMs = 5_000,
) {
  const deadline = Date.now() + timeoutMs
  for (;;) {
    const res = await call('/api/v1/deliverables', { ticketId }, token)
    if (
      res.status === 200 &&
      Array.isArray(res.body?.deliverables) &&
      res.body.deliverables.length > 0
    ) {
      return res.body.deliverables as any[]
    }
    if (Date.now() > deadline) {
      throw new Error(`timed out waiting for deliverable on ${ticketId}`)
    }
    await new Promise((r) => setTimeout(r, 30))
  }
}

test('canAccessTicket fails closed for non-admin when ticket has no initiator', () => {
  const db = openStore(':memory:')
  try {
    const now = Date.now()
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      'T-UNOWNED-1',
      't-unowned-1',
      'webhook:1',
      '{}',
      '[]',
      JSON.stringify({ source: 'webhook' }),
      now,
    )
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).run(
      'T-UNOWNED-2',
      't-unowned-2',
      'webhook:2',
      '{}',
      '[]',
      JSON.stringify({ initiator: '' }),
      now,
    )
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?)`,
    ).run('T-BOB-1', 't-bob-1', 'gui:bob', '{}', '[]', JSON.stringify({ initiator: 'bob' }), now)

    assert.equal(canAccessTicket(db, 'T-UNOWNED-1', { login: 'bob', admin: false }), false)
    assert.equal(canAccessTicket(db, 'T-UNOWNED-2', { login: 'bob', admin: false }), false)
    assert.equal(canAccessTicket(db, 'T-MISSING', { login: 'bob', admin: false }), false)
    assert.equal(canAccessTicket(db, 'T-BOB-1', { login: 'bob', admin: false }), true)
    assert.equal(canAccessTicket(db, 'T-BOB-1', { login: 'carol', admin: false }), false)

    assert.equal(canAccessTicket(db, 'T-UNOWNED-1', { login: 'alice', admin: true }), true)
    assert.equal(canAccessTicket(db, 'T-UNOWNED-2', { login: 'alice', admin: true }), true)
  } finally {
    db.close()
  }
})

test('read and diagnostic APIs enforce per-user tenant isolation while preserving admin and readonly_debug access', async (t) => {
  const hookLogsDir = tempDir('sa-read-authz-hooks-')
  const hookRunner = new ShellHookRunner({ hooksDir: hookLogsDir })
  const agent = new ScriptedAgent((input) => [
    { type: 'text', text: `Agent response for ${input.ticketId}` },
    {
      type: 'report',
      status: 'ready',
      summary: `Done ${input.ticketId}`,
      deliverable: {
        kind: 'document',
        title: `Deliverable for ${input.ticketId}`,
        body: `Body for ${input.ticketId}`,
        links: [],
      },
      usage: { inputTokens: 100, outputTokens: 50, costUsd: 0.01 },
    },
  ])

  const h = await clientHub(t, {
    agent,
    overrides: {
      allowlist: ['alice', 'bob'],
      hookRunner,
    },
  })

  const aliceToken = h.tokens.alice
  const bobToken = h.tokens.bob
  const readonlyToken = h.hub.users.add('dbg-observer', { scope: 'readonly_debug' })

  // 1. Alice (admin) and Bob (non-admin) each create a ticket via instruct/ask.
  const aliceAsk = await h.call(
    '/api/v1/instruct',
    { text: 'ALICE_SECRET_TASK_MARKER', requestId: 'alice-req-1' },
    aliceToken,
  )
  assert.equal(aliceAsk.status, 200)
  const aliceTriggerId = aliceAsk.body.triggerId as string

  const bobAsk = await h.call(
    '/api/v1/instruct',
    { text: 'BOB_OWN_TASK_MARKER', requestId: 'bob-req-1' },
    bobToken,
  )
  assert.equal(bobAsk.status, 200)
  const bobTriggerId = bobAsk.body.triggerId as string

  const allTickets = await waitForTicketCount(h.call, aliceToken, 2)
  const aliceTicket = allTickets.find((tk) =>
    String(tk.title ?? '').includes('ALICE_SECRET_TASK_MARKER'),
  )
  const bobTicket = allTickets.find((tk) => String(tk.title ?? '').includes('BOB_OWN_TASK_MARKER'))
  assert.ok(aliceTicket?.id, 'alice ticket should exist')
  assert.ok(bobTicket?.id, 'bob ticket should exist')

  await waitForDeliverableCount(h.call, aliceToken, aliceTicket.id)
  await waitForDeliverableCount(h.call, bobToken, bobTicket.id)

  // Find assignmentIds from trace so we can test run/stream.
  const aliceTrace = await h.call('/api/v1/trace', { ref: aliceTicket.id }, aliceToken)
  assert.equal(aliceTrace.status, 200)
  const aliceAssignId = (aliceTrace.body.entries as any[]).find((e) => e.assignmentId)
    ?.assignmentId as string
  assert.ok(aliceAssignId, 'alice assignmentId should exist')

  const bobTrace = await h.call('/api/v1/trace', { ref: bobTicket.id }, bobToken)
  assert.equal(bobTrace.status, 200)
  const bobAssignId = (bobTrace.body.entries as any[]).find((e) => e.assignmentId)
    ?.assignmentId as string
  assert.ok(bobAssignId, 'bob assignmentId should exist')

  // 2. Alice and Bob each create a plan.
  const alicePlanRes = await h.call(
    '/api/v1/plans/create',
    { title: 'ALICE_SECRET_PLAN_MARKER', bodyMarkdown: 'ALICE_PLAN_BODY_MARKER' },
    aliceToken,
  )
  assert.equal(alicePlanRes.status, 200)
  const alicePlanId = alicePlanRes.body.plan.id as number

  const bobPlanRes = await h.call(
    '/api/v1/plans/create',
    { title: 'BOB_OWN_PLAN_MARKER', bodyMarkdown: 'BOB_PLAN_BODY_MARKER' },
    bobToken,
  )
  assert.equal(bobPlanRes.status, 200)
  const bobPlanId = bobPlanRes.body.plan.id as number

  // Seed hook runs + logs, watches, wakeups, curated plan artifacts, and an unowned webhook ticket + run.
  const rawDb = openStore(h.dbPath)
  const aliceHookRunId = 'hr_alice_1'
  const bobHookRunId = 'hr_bob_1'
  const unownedTicketId = 'T-UNOWNED-WEBHOOK'
  const unownedAssignId = 'A-UNOWNED-WEBHOOK'
  try {
    const now = Date.now()
    const aliceLogPath = join(hookLogsDir, 'alice-hook.log')
    const bobLogPath = join(hookLogsDir, 'bob-hook.log')
    writeFileSync(aliceLogPath, 'ALICE_HOOK_LOG_SECRET_MARKER\n')
    writeFileSync(bobLogPath, 'BOB_HOOK_LOG_OWN_MARKER\n')

    insertHookRun(rawDb, {
      id: aliceHookRunId,
      hookId: 'hk-alice',
      hookName: 'Alice Hook',
      sourceScope: 'plan',
      event: 'plan.completed',
      entityId: String(alicePlanId),
      planId: alicePlanId,
      command: 'echo alice',
      cwd: hookLogsDir,
      timeoutMs: 5_000,
      visibility: 'summary',
      status: 'pending',
      triggeredBy: 'alice',
      createdAt: now,
    })
    finishHookRun(rawDb, aliceHookRunId, {
      status: 'succeeded',
      exitCode: 0,
      durationMs: 10,
      summary: 'ALICE_HOOK_SUMMARY_MARKER',
      logPath: aliceLogPath,
      finishedAt: now + 10,
    })

    insertHookRun(rawDb, {
      id: bobHookRunId,
      hookId: 'hk-bob',
      hookName: 'Bob Hook',
      sourceScope: 'plan',
      event: 'plan.completed',
      entityId: String(bobPlanId),
      planId: bobPlanId,
      command: 'echo bob',
      cwd: hookLogsDir,
      timeoutMs: 5_000,
      visibility: 'summary',
      status: 'pending',
      triggeredBy: 'bob',
      createdAt: now + 1,
    })
    finishHookRun(rawDb, bobHookRunId, {
      status: 'succeeded',
      exitCode: 0,
      durationMs: 10,
      summary: 'BOB_HOOK_SUMMARY_MARKER',
      logPath: bobLogPath,
      finishedAt: now + 11,
    })

    upsertPlanArtifact(rawDb, {
      planId: alicePlanId,
      key: 'alice-doc',
      kind: 'document',
      title: 'ALICE_CURATED_ARTIFACT_MARKER',
      body: 'Alice curated body',
      links: [],
      at: now,
    })
    upsertPlanArtifact(rawDb, {
      planId: bobPlanId,
      key: 'bob-doc',
      kind: 'document',
      title: 'BOB_CURATED_ARTIFACT_MARKER',
      body: 'Bob curated body',
      links: [],
      at: now,
    })

    insertExternalWatch(rawDb, {
      id: 'w_alice_plan',
      ownerKind: 'plan',
      ownerId: String(alicePlanId),
      target: { kind: 'plan', planId: alicePlanId },
      integrationId: 'int-1',
      mode: 'mcp_poll',
      label: 'ALICE_WATCH_MARKER',
      spec: { tool: 'check', arguments: {}, condition: 'changed' },
      triggerMode: 'once',
      status: 'active',
      intervalSec: 60,
      createdBy: 'alice',
      createdAt: now,
    })
    insertExternalWatch(rawDb, {
      id: 'w_bob_plan',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      target: { kind: 'plan', planId: bobPlanId },
      integrationId: 'int-1',
      mode: 'mcp_poll',
      label: 'BOB_WATCH_MARKER',
      spec: { tool: 'check', arguments: {}, condition: 'changed' },
      triggerMode: 'once',
      status: 'active',
      intervalSec: 60,
      createdBy: 'bob',
      createdAt: now,
    })
    insertScheduledWakeup(rawDb, {
      id: 'wk_alice_plan',
      ownerKind: 'plan',
      ownerId: String(alicePlanId),
      wakeKey: 'alice-wk',
      about: 'ALICE_WAKEUP_MARKER',
      wakeAt: now + 60_000,
      status: 'pending',
      autoChainCount: 0,
      createdAt: now,
    })
    insertScheduledWakeup(rawDb, {
      id: 'wk_bob_plan',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      wakeKey: 'bob-wk',
      about: 'BOB_WAKEUP_MARKER',
      wakeAt: now + 60_000,
      status: 'pending',
      autoChainCount: 0,
      createdAt: now,
    })

    // Unowned (webhook-initiated, no initiator) ticket + archived run for fail-closed verification.
    const unownedArchiveDir = join(hookLogsDir, 'unowned-archive')
    mkdirSync(unownedArchiveDir, { recursive: true })
    writeFileSync(
      join(unownedArchiveDir, 'stream.jsonl'),
      JSON.stringify({ type: 'text', text: 'UNOWNED_STREAM_SECRET_MARKER' }) + '\n',
    )
    rawDb
      .prepare(
        `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      )
      .run(
        unownedTicketId,
        't-unowned',
        'webhook:unowned',
        '{}',
        '[]',
        JSON.stringify({ source: 'webhook' }),
        now,
      )
    rawDb
      .prepare(
        `INSERT INTO journal (at, kind, ticket_id, assignment_id, data)
         VALUES (?, 'assignment.ended', ?, ?, ?)`,
      )
      .run(
        now,
        unownedTicketId,
        unownedAssignId,
        JSON.stringify({
          archive: unownedArchiveDir,
          durationMs: 25,
          usage: { inputTokens: 20, outputTokens: 10, costUsd: 0.002 },
        }),
      )
  } finally {
    rawDb.close()
  }

  // --- List endpoints: Bob sees ONLY Bob's resources, NEVER Alice's or unowned ---
  const bobPlans = await h.call('/api/v1/plans', { includeArchived: true }, bobToken)
  assert.equal(bobPlans.status, 200)
  assert.equal(
    bobPlans.body.plans.some((p: any) => p.id === alicePlanId),
    false,
    'bob plans list must omit alice plan',
  )
  assert.equal(
    bobPlans.body.plans.some((p: any) => p.id === bobPlanId),
    true,
    'bob plans list must include bob plan',
  )

  const bobTickets = await h.call('/api/v1/tickets', {}, bobToken)
  assert.equal(bobTickets.status, 200)
  assert.equal(
    bobTickets.body.tickets.some(
      (tk: any) => tk.id === aliceTicket.id || tk.id === unownedTicketId,
    ),
    false,
    'bob tickets list must omit alice and unowned tickets',
  )
  assert.equal(
    bobTickets.body.tickets.some((tk: any) => tk.id === bobTicket.id),
    true,
    'bob tickets list must include bob ticket',
  )

  const bobDeliverables = await h.call('/api/v1/deliverables', {}, bobToken)
  assert.equal(bobDeliverables.status, 200)
  const bobDelivJson = JSON.stringify(bobDeliverables.body)
  assert.equal(bobDelivJson.includes(aliceTicket.id), false)
  assert.equal(bobDelivJson.includes('ALICE_CURATED_ARTIFACT_MARKER'), false)
  assert.equal(bobDelivJson.includes(bobTicket.id), true)
  assert.equal(bobDelivJson.includes('BOB_CURATED_ARTIFACT_MARKER'), true)

  const bobHookRuns = await h.call('/api/v1/hooks/runs', {}, bobToken)
  assert.equal(bobHookRuns.status, 200)
  assert.equal(
    bobHookRuns.body.runs.some((r: any) => r.id === aliceHookRunId),
    false,
  )
  assert.equal(
    bobHookRuns.body.runs.some((r: any) => r.id === bobHookRunId),
    true,
  )
  const bobHookRunsForAlicePlan = await h.call(
    '/api/v1/hooks/runs',
    { planId: alicePlanId },
    bobToken,
  )
  assert.equal(bobHookRunsForAlicePlan.status, 200)
  assert.deepEqual(bobHookRunsForAlicePlan.body.runs, [])

  const bobWatches = await h.call('/api/v1/watches', {}, bobToken)
  assert.equal(bobWatches.status, 200)
  assert.equal(
    bobWatches.body.watches.some((w: any) => w.id === 'w_alice_plan'),
    false,
  )
  assert.equal(
    bobWatches.body.wakeups.some((w: any) => w.id === 'wk_alice_plan'),
    false,
  )
  assert.equal(
    bobWatches.body.watches.some((w: any) => w.id === 'w_bob_plan'),
    true,
  )
  assert.equal(
    bobWatches.body.wakeups.some((w: any) => w.id === 'wk_bob_plan'),
    true,
  )
  const bobWatchesForAlicePlan = await h.call('/api/v1/watches', { planId: alicePlanId }, bobToken)
  assert.equal(bobWatchesForAlicePlan.status, 200)
  assert.deepEqual(bobWatchesForAlicePlan.body, { watches: [], wakeups: [] })

  const bobConv = await h.call('/api/v1/conversation', {}, bobToken)
  assert.equal(bobConv.status, 200)
  const bobConvJson = JSON.stringify(bobConv.body)
  assert.equal(bobConvJson.includes('ALICE_SECRET_TASK_MARKER'), false)
  assert.equal(bobConvJson.includes(aliceTicket.id), false)
  assert.equal(bobConvJson.includes('BOB_OWN_TASK_MARKER'), true)

  // --- Detail, log, and diagnostic endpoints: Bob gets 403 on Alice's and unowned resources ---
  for (const [path, body] of [
    ['/api/v1/plans/detail', { planId: alicePlanId }],
    ['/api/v1/plans/activity', { planId: alicePlanId }],
    ['/api/v1/hooks/run-log', { runId: aliceHookRunId }],
    ['/api/v1/messages', { ticketId: aliceTicket.id }],
    ['/api/v1/messages', { ticketId: unownedTicketId }],
    ['/api/v1/updates', { ref: aliceTicket.id }],
    ['/api/v1/updates', { ref: aliceTriggerId }],
    ['/api/v1/updates', { ref: unownedTicketId }],
    ['/api/v1/why', { ref: aliceTicket.id }],
    ['/api/v1/why', { ref: aliceTriggerId }],
    ['/api/v1/why', { ref: unownedTicketId }],
    ['/api/v1/trace', { ref: aliceTicket.id }],
    ['/api/v1/trace', { ref: aliceTriggerId }],
    ['/api/v1/trace', { ref: unownedTicketId }],
    ['/api/v1/usage', { ticketId: aliceTicket.id }],
    ['/api/v1/usage', { ticketId: unownedTicketId }],
    ['/api/v1/replay', {}],
    ['/api/v1/metrics', {}],
    ['/api/v1/feedback', { ref: aliceTicket.id, label: 'correct' }],
    ['/api/v1/feedback', { ref: aliceTriggerId, label: 'correct' }],
    ['/api/v1/run', { assignmentId: 'A-DOES-NOT-EXIST' }],
    ['/api/v1/run/stream', { assignmentId: 'A-DOES-NOT-EXIST' }],
    ['/api/v1/run/stream', { assignmentId: aliceAssignId }],
    ['/api/v1/run/stream', { assignmentId: unownedAssignId }],
    ['/api/v1/context', { target: 'main' }],
    ['/api/v1/context', {}],
    ['/api/v1/context', { target: `plan:${alicePlanId}` }],
    ['/api/v1/context', { target: aliceTicket.id }],
    ['/api/v1/context', { target: unownedTicketId }],
  ] as [string, unknown][]) {
    const res = await h.call(path, body, bobToken)
    assert.equal(
      res.status,
      403,
      `expected 403 for bob on ${path} ${JSON.stringify(body)}, got ${res.status}: ${JSON.stringify(res.body)}`,
    )
  }

  // --- status, decision-log, memories / memories/detail, feedback isolation ---
  const aliceDecision = await h.call(
    '/api/v1/decision-log/add',
    {
      kind: 'decided',
      topic: 'alice-secret-topic',
      quote: 'ALICE_DECISION_QUOTE_MARKER',
      ticketId: aliceTicket.id,
    },
    aliceToken,
  )
  assert.equal(aliceDecision.status, 200)
  const bobDecision = await h.call(
    '/api/v1/decision-log/add',
    {
      kind: 'decided',
      topic: 'bob-own-topic',
      quote: 'BOB_DECISION_QUOTE_MARKER',
      ticketId: bobTicket.id,
    },
    aliceToken,
  )
  assert.equal(bobDecision.status, 200)

  const bobDecLog = await h.call('/api/v1/decision-log', {}, bobToken)
  assert.equal(bobDecLog.status, 200)
  assert.doesNotMatch(JSON.stringify(bobDecLog.body), /ALICE_DECISION_QUOTE_MARKER/)
  assert.match(JSON.stringify(bobDecLog.body), /BOB_DECISION_QUOTE_MARKER/)

  const alicePlanMemRes = await h.call(
    '/api/v1/memories/save',
    {
      scopeKind: 'plan',
      scopeId: String(alicePlanId),
      key: 'plan.alice_secret',
      abstract: 'ALICE_PLAN_MEMORY_ABSTRACT',
      content: 'ALICE_PLAN_MEMORY_CONTENT',
    },
    aliceToken,
  )
  assert.equal(alicePlanMemRes.status, 200)
  const alicePlanMemId = alicePlanMemRes.body.memory.id as number

  const aliceGlobalMemRes = await h.call(
    '/api/v1/memories/save',
    {
      scopeKind: 'global',
      key: 'git.alice_policy',
      abstract: 'ALICE_GLOBAL_MEMORY_ABSTRACT',
      content: 'ALICE_GLOBAL_MEMORY_CONTENT',
    },
    aliceToken,
  )
  assert.equal(aliceGlobalMemRes.status, 200)
  const aliceGlobalMemId = aliceGlobalMemRes.body.memory.id as number

  const bobPlanMemRes = await h.call(
    '/api/v1/memories/save',
    {
      scopeKind: 'plan',
      scopeId: String(bobPlanId),
      key: 'plan.bob_own',
      abstract: 'BOB_PLAN_MEMORY_ABSTRACT',
      content: 'BOB_PLAN_MEMORY_CONTENT',
    },
    aliceToken,
  )
  assert.equal(bobPlanMemRes.status, 200)
  const bobPlanMemId = bobPlanMemRes.body.memory.id as number

  const bobMemories = await h.call('/api/v1/memories', {}, bobToken)
  assert.equal(bobMemories.status, 200)
  assert.doesNotMatch(JSON.stringify(bobMemories.body), /ALICE_PLAN_MEMORY|ALICE_GLOBAL_MEMORY/)
  assert.match(JSON.stringify(bobMemories.body), /BOB_PLAN_MEMORY_ABSTRACT/)
  assert.equal(
    (await h.call('/api/v1/memories/detail', { id: alicePlanMemId }, bobToken)).status,
    403,
  )
  assert.equal(
    (await h.call('/api/v1/memories/detail', { id: aliceGlobalMemId }, bobToken)).status,
    403,
  )
  assert.equal((await h.call('/api/v1/memories/detail', { id: 999999 }, bobToken)).status, 403)
  assert.equal(
    (await h.call('/api/v1/memories/detail', { id: bobPlanMemId }, bobToken)).status,
    200,
  )
  assert.equal(
    (await h.call('/api/v1/memories/detail', { id: alicePlanMemId }, readonlyToken)).status,
    200,
  )
  assert.equal((await h.call('/api/v1/memories/detail', { id: 999999 }, aliceToken)).status, 404)

  // Seed dead effects for Alice, Bob, and unowned to verify /api/v1/status isolation.
  const statusDb = openStore(h.dbPath)
  try {
    const now = Date.now()
    statusDb
      .prepare(
        `INSERT INTO effect (kind, payload, attempts, next_at, last_error, done)
         VALUES (?, ?, 3, ?, ?, -1)`,
      )
      .run('post_comment', JSON.stringify({ ticketId: aliceTicket.id }), now, 'ALICE_ERR')
    statusDb
      .prepare(
        `INSERT INTO effect (kind, payload, attempts, next_at, last_error, done)
         VALUES (?, ?, 3, ?, ?, -1)`,
      )
      .run('post_comment', JSON.stringify({}), now, 'GLOBAL_UNOWNED_ERR')
    // Also insert a main-targeted watch owned by Bob to verify target validation.
    insertExternalWatch(statusDb, {
      id: 'w_bob_main_target',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      target: { kind: 'main' },
      integrationId: 'int-1',
      mode: 'webhook',
      label: 'BOB_MAIN_TARGET_WATCH',
      spec: {},
      triggerMode: 'once',
      status: 'active',
      intervalSec: 60,
      createdBy: 'bob',
      createdAt: now,
    })
  } finally {
    statusDb.close()
  }

  const bobStatus = await h.call('/api/v1/status', {}, bobToken)
  assert.equal(bobStatus.status, 200)
  assert.equal(bobStatus.body.code, 0)
  assert.doesNotMatch(
    JSON.stringify(bobStatus.body),
    /ALICE_ERR|GLOBAL_UNOWNED_ERR|ALICE_SECRET_TASK_MARKER/,
  )
  const aliceStatus = await h.call('/api/v1/status', {}, aliceToken)
  assert.equal(aliceStatus.status, 200)
  assert.equal(aliceStatus.body.code, 2)
  assert.match(JSON.stringify(aliceStatus.body), /ALICE_ERR/)
  assert.match(JSON.stringify(aliceStatus.body), /GLOBAL_UNOWNED_ERR/)

  // Verify Bob's main-targeted watch is excluded from /api/v1/watches.
  const bobWatchesAfterMain = await h.call('/api/v1/watches', {}, bobToken)
  assert.equal(bobWatchesAfterMain.status, 200)
  assert.doesNotMatch(JSON.stringify(bobWatchesAfterMain.body), /BOB_MAIN_TARGET_WATCH/)

  // Verify Bob can submit feedback on his own ticket, and admin gets 404 on missing run.
  assert.equal(
    (await h.call('/api/v1/feedback', { ref: bobTicket.id, label: 'correct' }, bobToken)).status,
    200,
  )
  assert.equal(
    (await h.call('/api/v1/run', { assignmentId: 'A-DOES-NOT-EXIST' }, aliceToken)).status,
    404,
  )
  assert.equal(
    (await h.call('/api/v1/run/stream', { assignmentId: 'A-DOES-NOT-EXIST' }, aliceToken)).status,
    404,
  )

  // debug/* endpoints return 403 before 404 for non-privileged callers on nonexistent IDs,
  // while admin retains 404.
  for (const [path, body] of [
    ['/api/v1/debug/ticket', { ticketId: 'T-DOES-NOT-EXIST' }],
    ['/api/v1/debug/assignment', { assignmentId: 'A-DOES-NOT-EXIST' }],
    ['/api/v1/debug/archive', { assignmentId: 'A-DOES-NOT-EXIST' }],
    ['/api/v1/debug/bundle', { scope: 'ticket', ref: 'T-DOES-NOT-EXIST' }],
  ] as [string, unknown][]) {
    assert.equal(
      (await h.call(path, body, bobToken)).status,
      403,
      `expected 403 for bob on missing ${path}`,
    )
    assert.equal(
      (await h.call(path, body, aliceToken)).status,
      404,
      `expected 404 for admin alice on missing ${path}`,
    )
  }

  // memories with limit <= 0 clamps identically to admin (1 item, not all items).
  const bobMemZero = await h.call('/api/v1/memories', { limit: 0 }, bobToken)
  assert.equal(bobMemZero.status, 200)
  assert.equal(bobMemZero.body.memories.length, 1)
  const bobMemNeg = await h.call('/api/v1/memories', { limit: -5 }, bobToken)
  assert.equal(bobMemNeg.status, 200)
  assert.equal(bobMemNeg.body.memories.length, 1)

  // Hub-wide usage for Bob only includes Bob's tickets (omits Alice's and unowned).
  const bobUsageAll = await h.call('/api/v1/usage', {}, bobToken)
  assert.equal(bobUsageAll.status, 200)
  assert.equal(
    bobUsageAll.body.tickets.some(
      (tk: any) => tk.ticketId === aliceTicket.id || tk.ticketId === unownedTicketId,
    ),
    false,
  )
  assert.equal(
    bobUsageAll.body.tickets.some((tk: any) => tk.ticketId === bobTicket.id),
    true,
  )

  // --- Bob CAN still access his own resources ---
  assert.equal((await h.call('/api/v1/plans/detail', { planId: bobPlanId }, bobToken)).status, 200)
  assert.equal(
    (await h.call('/api/v1/plans/activity', { planId: bobPlanId }, bobToken)).status,
    200,
  )
  const bobLog = await h.call('/api/v1/hooks/run-log', { runId: bobHookRunId }, bobToken)
  assert.equal(bobLog.status, 200)
  assert.match(bobLog.body.content, /BOB_HOOK_LOG_OWN_MARKER/)
  assert.equal((await h.call('/api/v1/messages', { ticketId: bobTicket.id }, bobToken)).status, 200)
  assert.equal((await h.call('/api/v1/updates', { ref: bobTicket.id }, bobToken)).status, 200)
  assert.equal((await h.call('/api/v1/updates', { ref: bobTriggerId }, bobToken)).status, 200)
  assert.equal((await h.call('/api/v1/why', { ref: bobTicket.id }, bobToken)).status, 200)
  assert.equal((await h.call('/api/v1/trace', { ref: bobTicket.id }, bobToken)).status, 200)
  assert.equal((await h.call('/api/v1/usage', { ticketId: bobTicket.id }, bobToken)).status, 200)
  assert.equal(
    (await h.call('/api/v1/run/stream', { assignmentId: bobAssignId }, bobToken)).status,
    200,
  )
  assert.equal(
    (await h.call('/api/v1/context', { target: `plan:${bobPlanId}` }, bobToken)).status,
    200,
  )
  assert.equal((await h.call('/api/v1/context', { target: bobTicket.id }, bobToken)).status, 200)

  // --- Admin Alice retains full access including unowned and main context ---
  assert.equal(
    (await h.call('/api/v1/run/stream', { assignmentId: unownedAssignId }, aliceToken)).status,
    200,
  )
  assert.equal((await h.call('/api/v1/context', { target: 'main' }, aliceToken)).status, 200)
  assert.equal((await h.call('/api/v1/replay', {}, aliceToken)).status, 200)
  assert.equal(
    (await h.call('/api/v1/plans/detail', { planId: bobPlanId }, aliceToken)).status,
    200,
  )

  // --- readonly_debug retains diagnostic visibility on allowed routes and stays blocked on restricted routes ---
  for (const [path, body] of [
    ['/api/v1/plans', { includeArchived: true }],
    ['/api/v1/plans/detail', { planId: alicePlanId }],
    ['/api/v1/plans/activity', { planId: alicePlanId }],
    ['/api/v1/hooks/runs', { planId: alicePlanId }],
    ['/api/v1/hooks/run-log', { runId: aliceHookRunId }],
    ['/api/v1/tickets', {}],
    ['/api/v1/deliverables', {}],
    ['/api/v1/watches', {}],
    ['/api/v1/why', { ref: aliceTicket.id }],
    ['/api/v1/trace', { ref: aliceTicket.id }],
    ['/api/v1/usage', { ticketId: aliceTicket.id }],
    ['/api/v1/metrics', {}],
    ['/api/v1/status', {}],
    ['/api/v1/decision-log', {}],
    ['/api/v1/memories', {}],
    ['/api/v1/context', { target: 'main' }],
  ] as [string, unknown][]) {
    const res = await h.call(path, body, readonlyToken)
    assert.equal(
      res.status,
      200,
      `expected 200 for readonly_debug on ${path}, got ${res.status}: ${JSON.stringify(res.body)}`,
    )
  }

  for (const [path, body] of [
    ['/api/v1/conversation', {}],
    ['/api/v1/updates', { ref: aliceTicket.id }],
    ['/api/v1/messages', { ticketId: aliceTicket.id }],
    ['/api/v1/replay', {}],
    ['/api/v1/run/stream', { assignmentId: aliceAssignId }],
    ['/api/v1/fs/dirs', {}],
  ] as [string, unknown][]) {
    const res = await h.call(path, body, readonlyToken)
    assert.equal(res.status, 403, `expected 403 for readonly_debug on ${path}, got ${res.status}`)
  }
})

test('conversation owner scoping fails closed on mixed-ownership cards, checks ticketId over planId, and paginates accurately', () => {
  const db = openStore(':memory:')
  try {
    let ts = 1_700_000_000_000
    const now = () => (ts += 100)

    // Seed plans and tickets for Alice and Bob.
    const alicePlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('alice-plan', 'Alice Plan', '', '', 0, 'alice', 1, ?, ?)`,
        )
        .run(now(), now()).lastInsertRowid,
    )
    const bobPlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('bob-plan', 'Bob Plan', '', '', 0, 'bob', 1, ?, ?)`,
        )
        .run(now(), now()).lastInsertRowid,
    )
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES (?, ?, ?, '{}', '[]', ?, ?)`,
    ).run('T-ALICE', 't-alice', 'gui:alice', JSON.stringify({ initiator: 'alice' }), now())
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, mandate, follows, placement, created_at)
       VALUES (?, ?, ?, '{}', '[]', ?, ?)`,
    ).run('T-BOB', 't-bob', 'gui:bob', JSON.stringify({ initiator: 'bob' }), now())

    // Seed triggers and proposals for Alice and Bob.
    db.prepare(
      `INSERT INTO trigger (id, thread_id, data, disposition, reason, received_at)
       VALUES (?, 'gui:main', ?, 'accepted', 'test', ?)`,
    ).run(
      'trig-alice',
      JSON.stringify({ id: 'trig-alice', actor: { login: 'alice' }, text: 'alice ask' }),
      now(),
    )
    db.prepare(
      `INSERT INTO control_proposal (
         id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at
       ) VALUES (?, 'trig-alice', 'alice', 'ticket', 'close', 'low', 'secret', '[]', '{}', 'pending', ?, ?)`,
    ).run('prop-alice', now(), now() + 60_000)
    db.prepare(
      `INSERT INTO control_proposal (
         id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at
       ) VALUES (?, 'trig-bob', 'bob', 'ticket', 'close', 'low', 'own', '[]', '{}', 'pending', ?, ?)`,
    ).run('prop-bob', now(), now() + 60_000)

    // 1. Mixed-ownership taskCards summary (Bob + Alice) must fail closed for Bob (no text/uiLinks leak).
    appendConversation(db, now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      text: 'MIXED_SUMMARY_ALICE_SECRET_TEXT',
      uiLinks: [{ id: 'u1', kind: 'ticket', label: 'ALICE_LINK', ticketId: 'T-ALICE' } as any],
      taskCards: [
        { ticketId: 'T-BOB', title: 'Bob', phase: 'ended', event: 'ready', summary: 'bob' },
        { ticketId: 'T-ALICE', title: 'Alice', phase: 'ended', event: 'ready', summary: 'alice' },
      ],
    })

    // 2. Single-owner taskCards (all Bob) is visible to Bob.
    appendConversation(db, now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      text: 'BOB_ONLY_TASK_CARDS_OK',
      taskCards: [
        { ticketId: 'T-BOB', title: 'Bob', phase: 'ended', event: 'ready', summary: 'bob' },
      ],
    })

    // 3. taskCards with all-Bob cards but Alice's triggerId must fail closed for Bob.
    appendConversation(db, now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      triggerId: 'trig-alice',
      text: 'FOREIGN_TRIGGER_ON_TASK_CARDS',
      taskCards: [
        { ticketId: 'T-BOB', title: 'Bob', phase: 'ended', event: 'ready', summary: 'bob' },
      ],
    })

    // 4. taskCard/taskCards with Alice's ticketId + Bob's planId must fail closed (ticketId takes precedence).
    appendConversation(db, now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      text: 'ALICE_TICKET_WITH_BOB_PLAN_CARD',
      taskCard: {
        ticketId: 'T-ALICE',
        planId: bobPlanId,
        title: 'Alice under Bob plan',
        phase: 'ended',
        event: 'ready',
        summary: 'alice secret',
      },
    })

    // 5. Mixed-ownership proposalCards (Bob + Alice) must fail closed for Bob.
    appendConversation(db, now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      text: 'MIXED_PROPOSAL_CARDS_SECRET',
      proposalCards: [{ proposalId: 'prop-bob' } as any, { proposalId: 'prop-alice' } as any],
    })

    // 5b. taskCards/proposalCards with all-Bob cards but foreign planId / planCardId / originTicketId must fail closed.
    appendConversation(db, now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      planId: alicePlanId,
      text: 'FOREIGN_PLAN_ID_ON_TASK_CARDS',
      taskCards: [
        { ticketId: 'T-BOB', title: 'Bob', phase: 'ended', event: 'ready', summary: 'bob' },
      ],
    })
    appendConversation(db, now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      originMeta: { ticketId: 'T-ALICE' } as any,
      text: 'FOREIGN_ORIGIN_TICKET_ON_PROPOSAL_CARDS',
      proposalCards: [{ proposalId: 'prop-bob' } as any],
    })

    const bobFiltered = readConversationPage(db, { ownerLogin: 'bob' })
    const bobTexts = bobFiltered.items.map((i) => i.text)
    assert.deepEqual(bobTexts, ['BOB_ONLY_TASK_CARDS_OK'])

    // Admin (ownerLogin omitted) still sees all 7 items.
    const adminAll = readConversationPage(db, {})
    assert.equal(adminAll.items.length, 7)
    assert.ok(alicePlanId > 0)

    // 6. Pagination (before / after / limit / hasMore / remainingOlder) with interleaved Alice & Bob rows.
    const bobIds: number[] = []
    for (let i = 1; i <= 5; i++) {
      appendConversation(db, now, {
        speaker: 'person',
        author: 'alice',
        to: 'main',
        text: `ALICE_MSG_${i}`,
        images: [{ data: 'AAAA'.repeat(100), mimeType: 'image/png', bytes: 300 }],
      })
      const id = appendConversation(db, now, {
        speaker: 'person',
        author: 'bob',
        to: 'main',
        text: `BOB_MSG_${i}`,
      })
      assert.equal(typeof id, 'number')
      bobIds.push(id!)
    }

    // Bob now has 6 total owned items (BOB_ONLY_TASK_CARDS_OK + BOB_MSG_1..5).
    const tail = readConversationPage(db, { ownerLogin: 'bob', limit: 2 })
    assert.deepEqual(
      tail.items.map((i) => i.text),
      ['BOB_MSG_4', 'BOB_MSG_5'],
    )
    assert.equal(tail.hasMore, true)
    assert.equal(tail.remainingOlder, 4)

    const prev = readConversationPage(db, {
      ownerLogin: 'bob',
      before: tail.items[0].id,
      limit: 2,
    })
    assert.deepEqual(
      prev.items.map((i) => i.text),
      ['BOB_MSG_2', 'BOB_MSG_3'],
    )
    assert.equal(prev.hasMore, true)
    assert.equal(prev.remainingOlder, 2)

    const oldest = readConversationPage(db, {
      ownerLogin: 'bob',
      before: prev.items[0].id,
      limit: 5,
    })
    assert.deepEqual(
      oldest.items.map((i) => i.text),
      ['BOB_ONLY_TASK_CARDS_OK', 'BOB_MSG_1'],
    )
    assert.equal(oldest.hasMore, false)
    assert.equal(oldest.remainingOlder, 0)

    const fwd = readConversationPage(db, {
      ownerLogin: 'bob',
      after: bobIds[0],
      limit: 2,
    })
    assert.deepEqual(
      fwd.items.map((i) => i.text),
      ['BOB_MSG_2', 'BOB_MSG_3'],
    )
    assert.equal(fwd.hasMore, true)
    assert.equal(fwd.remainingOlder, 0)

    const emptyTail = readConversationPage(db, {
      ownerLogin: 'bob',
      after: bobIds[4],
      limit: 2,
    })
    assert.equal(emptyTail.items.length, 0)
    assert.equal(emptyTail.hasMore, false)
    assert.equal(emptyTail.remainingOlder, 0)
  } finally {
    db.close()
  }
})

test('listExternalWatches and listScheduledWakeups SQL ownerLogin filter avoids >100 truncation and excludes main target', () => {
  const db = openStore(':memory:')
  try {
    const now = Date.now()
    const alicePlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('alice-p', 'Alice', '', '', 0, 'alice', 1, ?, ?)`,
        )
        .run(now, now).lastInsertRowid,
    )
    const bobPlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('bob-p', 'Bob', '', '', 0, 'bob', 1, ?, ?)`,
        )
        .run(now, now).lastInsertRowid,
    )

    // Insert Bob's older watch & wakeup first, then 105 newer Alice watches & 105 earlier Alice wakeups.
    insertExternalWatch(db, {
      id: 'w_bob_valid',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      target: { kind: 'plan', planId: bobPlanId },
      integrationId: 'int-1',
      mode: 'webhook',
      label: 'BOB_VALID_WATCH',
      spec: {},
      triggerMode: 'once',
      status: 'active',
      intervalSec: 60,
      createdBy: 'bob',
      createdAt: now - 10_000,
    })
    insertExternalWatch(db, {
      id: 'w_bob_main',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      target: { kind: 'main' },
      integrationId: 'int-1',
      mode: 'webhook',
      label: 'BOB_MAIN_WATCH',
      spec: {},
      triggerMode: 'once',
      status: 'active',
      intervalSec: 60,
      createdBy: 'bob',
      createdAt: now + 10_000,
    })
    insertScheduledWakeup(db, {
      id: 'wk_bob_valid',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      wakeKey: 'k-bob',
      about: 'BOB_WAKEUP',
      wakeAt: now + 900_000,
      status: 'pending',
      autoChainCount: 0,
      createdAt: now,
    })

    for (let i = 0; i < 105; i++) {
      insertExternalWatch(db, {
        id: `w_alice_${i}`,
        ownerKind: 'plan',
        ownerId: String(alicePlanId),
        target: { kind: 'plan', planId: alicePlanId },
        integrationId: 'int-1',
        mode: 'webhook',
        label: `ALICE_WATCH_${i}`,
        spec: {},
        triggerMode: 'once',
        status: 'active',
        intervalSec: 60,
        createdBy: 'alice',
        createdAt: now + i,
      })
      insertScheduledWakeup(db, {
        id: `wk_alice_${i}`,
        ownerKind: 'plan',
        ownerId: String(alicePlanId),
        wakeKey: `k-alice-${i}`,
        about: `ALICE_WAKEUP_${i}`,
        wakeAt: now + 1000 + i,
        status: 'pending',
        autoChainCount: 0,
        createdAt: now,
      })
    }

    const bobWatches = listExternalWatches(db, { ownerLogin: 'bob', status: 'active' })
    assert.deepEqual(
      bobWatches.map((w) => w.id),
      ['w_bob_valid'],
    )

    const bobWakeups = listScheduledWakeups(db, { ownerLogin: 'bob', status: 'pending' })
    assert.deepEqual(
      bobWakeups.map((w) => w.id),
      ['wk_bob_valid'],
    )
  } finally {
    db.close()
  }
})

test('listMemoryRecords SQL ownerLogin filter avoids >=200 truncation, honors limit up to 500, and clamps limit <= 0', () => {
  const db = openStore(':memory:')
  try {
    const base = 1_700_000_000_000
    const alicePlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('alice-mem-plan', 'Alice', '', '', 0, 'alice', 1, ?, ?)`,
        )
        .run(base, base).lastInsertRowid,
    )
    const bobPlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('bob-mem-plan', 'Bob', '', '', 0, ' bob ', 1, ?, ?)`,
        )
        .run(base, base).lastInsertRowid,
    )

    // Insert 205 older Bob memories (204 global + 1 plan-scoped) and 210 newer Alice memories.
    for (let i = 0; i < 204; i++) {
      insertMemoryRow(db, {
        horizon: 'long',
        scopeKind: 'global',
        scopeId: '',
        trust: 'confirmed',
        key: `bob/k-${i}`,
        abstract: `BOB_MEM_${i}`,
        status: 'active',
        sourceKind: 'human',
        createdBy: i === 0 ? ' bob ' : 'bob',
        createdAt: base + i,
        updatedAt: base + i,
      })
    }
    insertMemoryRow(db, {
      horizon: 'short',
      scopeKind: 'plan',
      scopeId: `plan:${bobPlanId}`,
      trust: 'confirmed',
      key: 'bob/plan-key',
      abstract: 'BOB_PLAN_MEM',
      status: 'active',
      sourceKind: 'agent',
      createdBy: 'router',
      createdAt: base + 204,
      updatedAt: base + 204,
    })

    for (let i = 0; i < 210; i++) {
      insertMemoryRow(db, {
        horizon: 'long',
        scopeKind: i === 0 ? 'plan' : 'global',
        scopeId: i === 0 ? String(alicePlanId) : '',
        trust: 'confirmed',
        key: `alice/k-${i}`,
        abstract: `ALICE_MEM_${i}`,
        status: 'active',
        sourceKind: 'human',
        createdBy: 'alice',
        createdAt: base + 10_000 + i,
        updatedAt: base + 10_000 + i,
      })
    }

    // Default limit (200) must still return 200 Bob memories (not truncated by 210 newer Alice rows).
    const bobDefault = listMemoryRecords(db, { ownerLogin: 'bob' })
    assert.equal(bobDefault.length, 200)
    assert.equal(
      bobDefault.every((m) => m.abstract.startsWith('BOB_')),
      true,
    )

    // Explicit limit: 500 returns all 205 Bob memories (including trimmed login & plan-scoped memory).
    const bobAll = listMemoryRecords(db, { ownerLogin: ' bob ', limit: 500 })
    assert.equal(bobAll.length, 205)
    assert.equal(
      bobAll.some((m) => m.abstract === 'BOB_PLAN_MEM'),
      true,
    )
    assert.equal(
      bobAll.every((m) => m.abstract.startsWith('BOB_')),
      true,
    )

    // limit <= 0 clamps to 1 (never returns all rows).
    assert.equal(listMemoryRecords(db, { ownerLogin: 'bob', limit: 0 }).length, 1)
    assert.equal(listMemoryRecords(db, { ownerLogin: 'bob', limit: -10 }).length, 1)
  } finally {
    db.close()
  }
})

test('listMemoryRecords ownerLogin uses plan INTEGER PRIMARY KEY index and handles scope_id edge cases', () => {
  const db = openStore(':memory:')
  try {
    const base = 1_700_000_000_000
    const bobPlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('bob-pk-plan', 'Bob', '', '', 0, 'bob', 1, ?, ?)`,
        )
        .run(base, base).lastInsertRowid,
    )
    const alicePlanId = Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, summary, body_markdown, status, initiator, version, created_at, updated_at)
           VALUES ('alice-pk-plan', 'Alice', '', '', 0, 'alice', 1, ?, ?)`,
        )
        .run(base, base).lastInsertRowid,
    )

    const explainOwnerQuery = (filter: Parameters<typeof listMemoryRecords>[1]): string[] => {
      let capturedSql = ''
      let capturedParams: unknown[] = []
      const proxyDb = new Proxy(db, {
        get(target, prop, receiver) {
          if (prop === 'prepare') {
            return (sql: string) => {
              const stmt = target.prepare(sql)
              if (sql.includes('FROM memory')) {
                capturedSql = sql
                return new Proxy(stmt, {
                  get(stmtTarget, stmtProp, stmtReceiver) {
                    if (stmtProp === 'all') {
                      return (...args: unknown[]) => {
                        capturedParams = args
                        return stmtTarget.all(...(args as Parameters<typeof stmtTarget.all>))
                      }
                    }
                    const value = Reflect.get(stmtTarget, stmtProp, stmtReceiver)
                    return typeof value === 'function' ? value.bind(stmtTarget) : value
                  },
                })
              }
              return stmt
            }
          }
          const value = Reflect.get(target, prop, receiver)
          return typeof value === 'function' ? value.bind(target) : value
        },
      })
      listMemoryRecords(proxyDb, filter)
      assert.ok(capturedSql.length > 0, 'expected listMemoryRecords to execute a memory SELECT')
      const rows = db
        .prepare(`EXPLAIN QUERY PLAN ${capturedSql}`)
        .all(...(capturedParams as Parameters<ReturnType<typeof db.prepare>['all']>)) as Array<{
        detail: string
      }>
      return rows.map((row) => row.detail)
    }

    for (const filter of [
      { ownerLogin: 'bob', limit: 200 },
      { ownerLogin: 'bob', scopeKind: 'plan' as const, limit: 200 },
    ]) {
      const planDetails = explainOwnerQuery(filter)
      assert.equal(
        planDetails.some((detail) =>
          detail.includes('SEARCH p USING INTEGER PRIMARY KEY (rowid=?)'),
        ),
        true,
        `expected primary key probe on plan p, got:\n${planDetails.join('\n')}`,
      )
      assert.equal(
        planDetails.some((detail) => /\bSCAN p\b/.test(detail)),
        false,
        `expected no full scan of plan p, got:\n${planDetails.join('\n')}`,
      )
    }

    const cases: Array<{ key: string; scopeId: string; expectedForBob: boolean }> = [
      { key: 'bob/numeric', scopeId: String(bobPlanId), expectedForBob: true },
      { key: 'bob/prefixed', scopeId: `plan:${bobPlanId}`, expectedForBob: true },
      { key: 'bob/padded-prefixed', scopeId: ` plan:${bobPlanId} `, expectedForBob: true },
      { key: 'bob/padded-numeric', scopeId: ` ${bobPlanId} `, expectedForBob: true },
      { key: 'bob/leading-zero', scopeId: `0${bobPlanId}`, expectedForBob: false },
      { key: 'bob/trailing-alpha', scopeId: `${bobPlanId}abc`, expectedForBob: false },
      { key: 'bob/space-after-colon', scopeId: `plan: ${bobPlanId}`, expectedForBob: false },
      { key: 'bob/uppercase-prefix', scopeId: `PLAN:${bobPlanId}`, expectedForBob: false },
      { key: 'bob/empty-scope', scopeId: '', expectedForBob: false },
      { key: 'alice/numeric', scopeId: String(alicePlanId), expectedForBob: false },
      { key: 'alice/prefixed', scopeId: `plan:${alicePlanId}`, expectedForBob: false },
    ]

    for (let i = 0; i < cases.length; i++) {
      const tc = cases[i]!
      insertMemoryRow(db, {
        horizon: 'short',
        scopeKind: 'plan',
        scopeId: tc.scopeId,
        trust: 'confirmed',
        key: tc.key,
        abstract: `MEM_${tc.key}`,
        status: 'active',
        sourceKind: 'agent',
        createdBy: 'router',
        createdAt: base + i,
        updatedAt: base + i,
      })
    }

    const bobRows = listMemoryRecords(db, { ownerLogin: 'bob', scopeKind: 'plan', limit: 200 })
    assert.deepEqual(
      bobRows.map((row) => row.key).sort(),
      cases
        .filter((tc) => tc.expectedForBob)
        .map((tc) => tc.key)
        .sort(),
    )

    const aliceRows = listMemoryRecords(db, { ownerLogin: 'alice', scopeKind: 'plan', limit: 200 })
    assert.deepEqual(aliceRows.map((row) => row.key).sort(), ['alice/numeric', 'alice/prefixed'])
  } finally {
    db.close()
  }
})

test('hooks read endpoints redact secrets and omit host paths for non-admin and readonly_debug over HTTP and WS', async (t) => {
  const hookLogsDir = tempDir('sa-hook-redact-logs-')
  const projDir = tempDir('sa-hook-redact-proj-')
  const hookRunner = new ShellHookRunner({ hooksDir: hookLogsDir })

  const INERT_VAR_TOKEN = 'inert-var-token-9876543210'
  const INERT_VAR_MARKER = 'inert-var-marker-value'
  const INERT_CMD_TOKEN = 'inert-cmd-token-1234567890'
  const INERT_QUERY_KEY = 'inert-query-key-abcdef1234'
  const INERT_LOG_TOKEN = 'inert-log-token-1234567890'
  const INERT_ERR_KEY = 'sk-inertErrorKey1234567890'

  const h = await clientHub(t, {
    overrides: {
      allowlist: ['alice', 'bob'],
      hookRunner,
      hooks: [
        {
          id: 'host-cwd-hook',
          name: 'Host CWD Hook',
          enabled: true,
          scope: 'global',
          on: ['plan.completed'],
          priority: 100,
          action: {
            type: 'command',
            command: `curl -H "Authorization: Bearer ${INERT_CMD_TOKEN}" "https://example.test/hook?api_key=${INERT_QUERY_KEY}"`,
            cwd: projDir,
            timeoutMs: 5_000,
          },
          visibility: 'summary',
          vars: {
            API_TOKEN: INERT_VAR_TOKEN,
            CUSTOM_MARKER: INERT_VAR_MARKER,
          },
        },
        {
          id: 'symbolic-project-hook',
          name: 'Symbolic Project Hook',
          enabled: true,
          scope: 'global',
          on: ['plan.completed'],
          priority: 101,
          action: {
            type: 'command',
            command: 'echo project-ok',
            cwd: 'project',
            timeoutMs: 5_000,
          },
          visibility: 'summary',
        },
        {
          id: 'symbolic-hubdir-hook',
          name: 'Symbolic Hub Dir Hook',
          enabled: true,
          scope: 'global',
          on: ['plan.cancelled'],
          priority: 102,
          action: {
            type: 'command',
            command: 'echo hubdir-ok',
            cwd: 'hub_dir',
            timeoutMs: 5_000,
          },
          visibility: 'summary',
        },
      ],
    },
  })

  const aliceToken = h.tokens.alice
  const bobToken = h.tokens.bob
  const readonlyToken = h.hub.users.add('readonly-hook-observer', { scope: 'readonly_debug' })

  const alicePlanRes = await h.call(
    '/api/v1/plans/create',
    { title: 'Alice Hook Plan' },
    aliceToken,
  )
  assert.equal(alicePlanRes.status, 200)
  const alicePlanId = alicePlanRes.body.plan.id as number

  const bobPlanRes = await h.call('/api/v1/plans/create', { title: 'Bob Hook Plan' }, bobToken)
  assert.equal(bobPlanRes.status, 200)
  const bobPlanId = bobPlanRes.body.plan.id as number

  const aliceRunId = 'hr_redact_alice_1'
  const bobRunId = 'hr_redact_bob_1'
  const aliceLogPath = join(hookLogsDir, 'alice-secret.log')
  const bobLogPath = join(hookLogsDir, 'bob-secret.log')
  const aliceContextPath = join(hookLogsDir, 'alice-secret.context.json')
  const bobContextPath = join(hookLogsDir, 'bob-secret.context.json')
  writeFileSync(aliceLogPath, `Authorization: Bearer ${INERT_LOG_TOKEN}\nalice diagnostic ok\n`)
  writeFileSync(bobLogPath, `Authorization: Bearer ${INERT_LOG_TOKEN}\nbob diagnostic ok\n`)
  writeFileSync(aliceContextPath, '{}')
  writeFileSync(bobContextPath, '{}')

  const rawDb = openStore(h.dbPath)
  try {
    const now = Date.now()
    for (const [runId, planId, triggeredBy, logPath, contextPath] of [
      [aliceRunId, alicePlanId, 'alice', aliceLogPath, aliceContextPath],
      [bobRunId, bobPlanId, 'bob', bobLogPath, bobContextPath],
    ] as const) {
      insertHookRun(rawDb, {
        id: runId,
        hookId: 'host-cwd-hook',
        hookName: 'Host CWD Hook',
        sourceScope: 'global',
        event: 'plan.completed',
        entityId: String(planId),
        planId,
        command: `curl -H "Authorization: Bearer ${INERT_CMD_TOKEN}" https://example.test`,
        cwd: projDir,
        timeoutMs: 5_000,
        visibility: 'summary',
        status: 'pending',
        triggeredBy,
        createdAt: now,
      })
      finishHookRun(rawDb, runId, {
        status: 'failed',
        exitCode: 1,
        durationMs: 25,
        summary: `Authorization: Bearer ${INERT_LOG_TOKEN}`,
        error: `upstream failed with ${INERT_ERR_KEY}`,
        logPath,
        contextPath,
        finishedAt: now + 25,
      })
      rawDb
        .prepare('UPDATE hook_run SET artifacts_json = ? WHERE id = ?')
        .run(JSON.stringify([{ apiToken: INERT_VAR_TOKEN, note: 'safe-note' }]), runId)
    }
  } finally {
    rawDb.close()
  }

  const callGet = async (path: string, token: string) => {
    const res = await fetch(`${h.url}${path}`, {
      method: 'GET',
      headers: { Authorization: `Bearer ${token}` },
    })
    return { status: res.status, body: (await res.json()) as any }
  }

  const openWsRpc = async (token: string) => {
    const ws = new WebSocket(
      `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(token)}`,
    )
    await new Promise<void>((resolve, reject) => {
      ws.onopen = () => resolve()
      ws.onerror = reject
    })
    t.after(() => ws.close())
    let seq = 0
    return (op: string, body: unknown = {}) =>
      new Promise<any>((resolve) => {
        const id = `ws_${++seq}`
        const onMsg = (ev: MessageEvent) => {
          const msg = JSON.parse(String(ev.data))
          if (msg.id === id) {
            ws.removeEventListener('message', onMsg)
            resolve(msg)
          }
        }
        ws.addEventListener('message', onMsg)
        ws.send(JSON.stringify({ id, op, body }))
      })
  }

  const assertSanitizedHooksPayload = (payload: any, label: string) => {
    const serialized = JSON.stringify(payload)
    assert.equal(serialized.includes(INERT_VAR_TOKEN), false, `${label}: leaked INERT_VAR_TOKEN`)
    assert.equal(serialized.includes(INERT_VAR_MARKER), false, `${label}: leaked INERT_VAR_MARKER`)
    assert.equal(serialized.includes(INERT_CMD_TOKEN), false, `${label}: leaked INERT_CMD_TOKEN`)
    assert.equal(serialized.includes(INERT_QUERY_KEY), false, `${label}: leaked INERT_QUERY_KEY`)
    assert.equal(serialized.includes(projDir), false, `${label}: leaked projDir`)

    const hostHook = (payload.hooks as any[]).find((hk) => hk.id === 'host-cwd-hook')
    assert.ok(hostHook, `${label}: host-cwd-hook present`)
    assert.deepEqual(hostHook.vars, {
      API_TOKEN: '[REDACTED]',
      CUSTOM_MARKER: '[REDACTED]',
    })
    assert.match(hostHook.action.command, /Bearer \[REDACTED\]/)
    assert.match(hostHook.action.command, /api_key=\[REDACTED\]/)
    assert.equal('cwd' in hostHook.action, false, `${label}: raw host action.cwd must be omitted`)

    const projHook = (payload.hooks as any[]).find((hk) => hk.id === 'symbolic-project-hook')
    assert.equal(projHook?.action?.cwd, 'project', `${label}: symbolic project cwd preserved`)
    const hubDirHook = (payload.hooks as any[]).find((hk) => hk.id === 'symbolic-hubdir-hook')
    assert.equal(hubDirHook?.action?.cwd, 'hub_dir', `${label}: symbolic hub_dir cwd preserved`)
  }

  const assertSanitizedRunsPayload = (payload: any, expectedRunIds: string[], label: string) => {
    const serialized = JSON.stringify(payload)
    assert.equal(serialized.includes(INERT_LOG_TOKEN), false, `${label}: leaked INERT_LOG_TOKEN`)
    assert.equal(serialized.includes(INERT_CMD_TOKEN), false, `${label}: leaked INERT_CMD_TOKEN`)
    assert.equal(serialized.includes(INERT_ERR_KEY), false, `${label}: leaked INERT_ERR_KEY`)
    assert.equal(serialized.includes(INERT_VAR_TOKEN), false, `${label}: leaked INERT_VAR_TOKEN`)
    assert.equal(serialized.includes(projDir), false, `${label}: leaked projDir`)
    assert.equal(serialized.includes(aliceLogPath), false, `${label}: leaked aliceLogPath`)
    assert.equal(serialized.includes(bobLogPath), false, `${label}: leaked bobLogPath`)
    assert.equal(serialized.includes(aliceContextPath), false, `${label}: leaked aliceContextPath`)
    assert.equal(serialized.includes(bobContextPath), false, `${label}: leaked bobContextPath`)

    const runs = payload.runs as any[]
    assert.deepEqual(
      runs.map((r) => r.id).sort(),
      [...expectedRunIds].sort(),
      `${label}: expected run IDs`,
    )
    for (const run of runs) {
      assert.equal('logPath' in run, false, `${label}: logPath omitted`)
      assert.equal('contextPath' in run, false, `${label}: contextPath omitted`)
      assert.equal('cwd' in run, false, `${label}: raw host cwd omitted`)
      assert.match(run.command, /Bearer \[REDACTED\]/)
      assert.match(run.summary, /Bearer \[REDACTED\]/)
      assert.match(run.error, /\[REDACTED_KEY\]/)
      assert.deepEqual(run.artifacts, [{ apiToken: '[REDACTED]', note: 'safe-note' }])
    }
  }

  // 1. Standard non-admin (bob) over HTTP GET.
  const bobHooksHttp = await callGet('/api/v1/hooks', bobToken)
  assert.equal(bobHooksHttp.status, 200)
  assertSanitizedHooksPayload(bobHooksHttp.body, 'bob HTTP hooks')

  const bobRunsHttp = await callGet('/api/v1/hooks/runs', bobToken)
  assert.equal(bobRunsHttp.status, 200)
  assertSanitizedRunsPayload(bobRunsHttp.body, [bobRunId], 'bob HTTP hooks/runs')

  const bobOwnLogHttp = await callGet(`/api/v1/hooks/run-log?runId=${bobRunId}`, bobToken)
  assert.equal(bobOwnLogHttp.status, 200)
  assert.equal(bobOwnLogHttp.body.content.includes(INERT_LOG_TOKEN), false)
  assert.match(bobOwnLogHttp.body.content, /Authorization: Bearer \[REDACTED\]/)
  assert.match(bobOwnLogHttp.body.content, /bob diagnostic ok/)
  assert.equal('logPath' in bobOwnLogHttp.body, false)

  // Ownership check remains enforced for standard non-admin callers.
  const bobOtherLogHttp = await callGet(`/api/v1/hooks/run-log?runId=${aliceRunId}`, bobToken)
  assert.equal(bobOtherLogHttp.status, 403)

  // 2. readonly_debug caller over HTTP GET.
  const roHooksHttp = await callGet('/api/v1/hooks', readonlyToken)
  assert.equal(roHooksHttp.status, 200)
  assertSanitizedHooksPayload(roHooksHttp.body, 'readonly_debug HTTP hooks')

  const roRunsHttp = await callGet('/api/v1/hooks/runs', readonlyToken)
  assert.equal(roRunsHttp.status, 200)
  assertSanitizedRunsPayload(roRunsHttp.body, [aliceRunId, bobRunId], 'readonly_debug HTTP runs')

  const roLogHttp = await callGet(`/api/v1/hooks/run-log?runId=${aliceRunId}`, readonlyToken)
  assert.equal(roLogHttp.status, 200)
  assert.equal(roLogHttp.body.content.includes(INERT_LOG_TOKEN), false)
  assert.match(roLogHttp.body.content, /Authorization: Bearer \[REDACTED\]/)
  assert.match(roLogHttp.body.content, /alice diagnostic ok/)
  assert.equal('logPath' in roLogHttp.body, false)

  // 3. WebSocket /api/v1/ws RPC enforces identical sanitization for non-admin and readonly_debug.
  const bobWs = await openWsRpc(bobToken)
  const bobHooksWs = await bobWs('hooks')
  assert.equal(bobHooksWs.ok, true)
  assertSanitizedHooksPayload(bobHooksWs.data, 'bob WS hooks')

  const bobRunsWs = await bobWs('hooks/runs')
  assert.equal(bobRunsWs.ok, true)
  assertSanitizedRunsPayload(bobRunsWs.data, [bobRunId], 'bob WS hooks/runs')

  const bobLogWs = await bobWs('hooks/run-log', { runId: bobRunId })
  assert.equal(bobLogWs.ok, true)
  assert.equal(bobLogWs.data.content.includes(INERT_LOG_TOKEN), false)
  assert.match(bobLogWs.data.content, /Authorization: Bearer \[REDACTED\]/)
  assert.equal('logPath' in bobLogWs.data, false)

  const roWs = await openWsRpc(readonlyToken)
  const roHooksWs = await roWs('hooks')
  assert.equal(roHooksWs.ok, true)
  assertSanitizedHooksPayload(roHooksWs.data, 'readonly_debug WS hooks')

  const roRunsWs = await roWs('hooks/runs')
  assert.equal(roRunsWs.ok, true)
  assertSanitizedRunsPayload(roRunsWs.data, [aliceRunId, bobRunId], 'readonly_debug WS hooks/runs')

  const roLogWs = await roWs('hooks/run-log', { runId: aliceRunId })
  assert.equal(roLogWs.ok, true)
  assert.equal(roLogWs.data.content.includes(INERT_LOG_TOKEN), false)
  assert.match(roLogWs.data.content, /Authorization: Bearer \[REDACTED\]/)
  assert.equal('logPath' in roLogWs.data, false)

  // 4. Admin (alice) retains full unredacted visibility for hook management and debugging.
  const adminHooksHttp = await callGet('/api/v1/hooks', aliceToken)
  assert.equal(adminHooksHttp.status, 200)
  const adminHostHook = (adminHooksHttp.body.hooks as any[]).find((hk) => hk.id === 'host-cwd-hook')
  assert.deepEqual(adminHostHook.vars, {
    API_TOKEN: INERT_VAR_TOKEN,
    CUSTOM_MARKER: INERT_VAR_MARKER,
  })
  assert.equal(adminHostHook.action.cwd, projDir)
  assert.equal(adminHostHook.action.command.includes(INERT_CMD_TOKEN), true)

  const adminRunsHttp = await callGet('/api/v1/hooks/runs', aliceToken)
  assert.equal(adminRunsHttp.status, 200)
  const adminAliceRun = (adminRunsHttp.body.runs as any[]).find((r) => r.id === aliceRunId)
  assert.equal(adminAliceRun.cwd, projDir)
  assert.equal(adminAliceRun.logPath, aliceLogPath)
  assert.equal(adminAliceRun.contextPath, aliceContextPath)
  assert.equal(adminAliceRun.command.includes(INERT_CMD_TOKEN), true)
  assert.equal(adminAliceRun.summary.includes(INERT_LOG_TOKEN), true)
  assert.equal(adminAliceRun.error.includes(INERT_ERR_KEY), true)

  const adminLogHttp = await callGet(`/api/v1/hooks/run-log?runId=${aliceRunId}`, aliceToken)
  assert.equal(adminLogHttp.status, 200)
  assert.equal(adminLogHttp.body.logPath, aliceLogPath)
  assert.equal(adminLogHttp.body.content.includes(INERT_LOG_TOKEN), true)
})
