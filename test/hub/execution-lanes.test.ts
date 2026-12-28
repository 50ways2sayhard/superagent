// Concurrency, latency, and regression tests for independent non-blocking Hub execution lanes.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { DEFAULT_SETTINGS, DEFAULT_TIMING } from '../../src/config/defaults.ts'
import { loadHubConfig } from '../../src/config/hub.ts'
import type { IntegrationManagerPort, McpCallResult } from '../../src/domain/integration.ts'
import type { Source } from '../../src/domain/source.ts'
import type { ChannelAddress } from '../../src/domain/trigger.ts'
import type { AssignmentSpec, Executor, ExecutorEvents } from '../../src/protocol/assignment.ts'
import { openHub } from '../../src/hub/hub.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'
import { claimNextEffect } from '../../src/hub/engine/effects.ts'
import { pollDueWatches } from '../../src/hub/orchestration/notices.ts'
import { EFFECT_PRIORITY, insertEffect, listDueEffects } from '../../src/hub/repos/effects.ts'
import { insertExternalWatch, getExternalWatchById } from '../../src/hub/repos/watches.ts'
import { openStore } from '../../src/hub/store/db.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { defaultClientSources, tempDbPath } from '../support/fakes.ts'

function guiMsg(id: string, text: string): GuiEvent {
  return {
    source: 'gui',
    kind: 'instruct',
    requestId: id,
    login: 'alice',
    text,
    thread: `gui:${id}`,
  }
}

function deferred<T = void>() {
  let resolve!: (value: T | PromiseLike<T>) => void
  let reject!: (reason?: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

function waitUntil(cond: () => boolean, timeoutMs = 2_000): Promise<void> {
  if (cond()) return Promise.resolve()
  return new Promise((resolve, reject) => {
    const start = Date.now()
    const iv = setInterval(() => {
      if (cond()) {
        clearInterval(iv)
        resolve()
        return
      }
      if (Date.now() - start >= timeoutMs) {
        clearInterval(iv)
        reject(new Error(`waitUntil timed out after ${timeoutMs}ms`))
      }
    }, 5)
  })
}

function makeFakeIntegrations(
  callMcpTool: (
    integrationId: string,
    toolName: string,
    args: Record<string, unknown>,
  ) => Promise<McpCallResult>,
): IntegrationManagerPort {
  return {
    list: () => [],
    get: () => null,
    drivers: () => [],
    save: async () => {
      throw new Error('not implemented')
    },
    delete: async () => true,
    testConnection: async () => ({ ok: true, summary: 'ok' }),
    syncNow: async () => ({ ok: true, refreshed: [], errors: {} }),
    handleWebhook: async () => ({ status: 200, body: { ok: true } }),
    listMcpTools: async () => [],
    callMcpTool: (integrationId, toolName, args) => callMcpTool(integrationId, toolName, args),
    resolveWorkerMcps: () => [],
    subscribeChanged: () => () => {},
    start: async () => {},
    close: async () => {},
  }
}

test('execution lanes: launch, cancel, and runOutbox dispatch in <100ms while 5s eval and 5s MCP watch block, and stay responsive during cancel grace', async () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000

  const evalStarted = deferred<void>()
  const releaseEval = deferred<void>()
  const watchStarted = deferred<void>()
  const releaseWatch = deferred<void>()
  const launchStarted = deferred<number>()
  const cancelStarted = deferred<number>()
  const releaseCancel = deferred<void>()

  const launchedIds: string[] = []
  const cancelledIds: string[] = []
  const runningAssignments = new Set<string>()
  let events: ExecutorEvents | undefined

  const executor: Executor = {
    profiles: [],
    attach(onEvents) {
      events = onEvents
    },
    launch(spec: AssignmentSpec) {
      const launchedAt = performance.now()
      launchedIds.push(spec.assignmentId)
      runningAssignments.add(spec.assignmentId)
      launchStarted.resolve(launchedAt)
      events?.accepted(spec.assignmentId)
    },
    async cancel(assignmentId: string) {
      const cancelledAt = performance.now()
      cancelledIds.push(assignmentId)
      cancelStarted.resolve(cancelledAt)
      // Simulate a slow CANCEL_GRACE_MS wait (up to 10s in CliAgent).
      const timer = setTimeout(() => releaseCancel.resolve(), 5_000)
      try {
        await releaseCancel.promise
      } finally {
        clearTimeout(timer)
      }
      runningAssignments.delete(assignmentId)
      events?.ended(assignmentId, { reason: 'turn_end' })
    },
    busy: () => runningAssignments.size > 0,
    idle: async () => {
      await waitUntil(() => runningAssignments.size === 0, 5_000)
    },
    close: async () => {},
  }

  const outboxDelivered: { address: ChannelAddress; body: string; at: number }[] = []
  const outboxSent = deferred<number>()
  const fakeOutboxSource: Source<any> = {
    name: 'webhook_out',
    translate: () => ({ kind: 'filtered', reason: 'unhandled' }),
    resolveArtifact: () => null,
    async send(address, body) {
      const sentAt = performance.now()
      outboxDelivered.push({ address, body, at: sentAt })
      outboxSent.resolve(sentAt)
    },
  }

  let engine!: SessionEngine
  let midTurnAcceptDoneMs = 0

  const mainSession: MainSession = {
    bind(e) {
      engine = e
    },
    async route(candidates: Candidate[]): Promise<Route[]> {
      evalStarted.resolve()
      // Mid-turn tool call: accept the candidate immediately while route() stays blocked for 5 seconds.
      engine.route(candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const })))
      midTurnAcceptDoneMs = performance.now()

      // Block the LLM turn for 5 seconds (released early once latency checks pass).
      const timer = setTimeout(() => releaseEval.resolve(), 5_000)
      try {
        await releaseEval.promise
      } finally {
        clearTimeout(timer)
      }
      return []
    },
  }

  const integrations = makeFakeIntegrations(async () => {
    watchStarted.resolve()
    const timer = setTimeout(() => releaseWatch.resolve(), 5_000)
    try {
      await releaseWatch.promise
    } finally {
      clearTimeout(timer)
    }
    return {
      content: [{ type: 'text', text: '{"state":"open"}' }],
      rawText: '{"state":"open"}',
      isError: false,
      truncated: false,
    }
  })

  // Seed a due MCP watch before opening the Hub.
  const seedDb = openStore(dbPath)
  insertExternalWatch(seedDb, {
    id: 'wch_slow_1',
    ownerKind: 'user',
    ownerId: 'alice',
    target: { kind: 'main' },
    integrationId: 'slow-mcp',
    mode: 'mcp_poll',
    label: 'Slow MCP watch',
    spec: { tool: 'check_status', arguments: {}, condition: 'equals', expected: 'merged' },
    triggerMode: 'once',
    status: 'active',
    intervalSec: 60,
    nextPollAt: now - 1_000,
    createdBy: 'alice',
    createdAt: now - 5_000,
  })
  seedDb.close()

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [fakeOutboxSource],
    mainSession,
    executor,
    integrations,
    timing: { watchTimeoutMs: 10_000, effectConcurrency: 4 },
    now: () => now,
  })

  try {
    // Start periodic pump so the slow MCP watch lane starts polling in the background.
    hub.start({ pumpMs: 100 })
    await watchStarted.promise

    // Trigger a slow 5-second eval turn while the 5-second MCP watch is active.
    hub.receive(guiMsg('mid-turn-1', 'run long turn with mid-turn worker launch'))
    await evalStarted.promise

    // 1. Mid-turn `launch` must start the worker in <100ms BEFORE mainSession.route() or MCP watch finish.
    const launchedAt = await launchStarted.promise
    const launchLatencyMs = Math.max(0, launchedAt - midTurnAcceptDoneMs)
    assert.ok(
      launchLatencyMs < 100,
      `expected mid-turn launch in <100ms while 5s eval & 5s watch block, got ${launchLatencyMs.toFixed(1)}ms`,
    )
    const midTurnTicketId = hub.tickets()[0]?.id
    assert.ok(midTurnTicketId, 'mid-turn route must have created a ticket')

    // 2. `cancel` must dispatch in <100ms while both 5s eval and 5s MCP watch are still blocked.
    const stopRes = hub.stopTicket(
      midTurnTicketId,
      { login: 'alice', admin: true },
      'user cancelled',
    )
    const cancelStartMs = performance.now()
    assert.equal(stopRes, 'stopped')
    const cancelledAt = await cancelStarted.promise
    const cancelLatencyMs = Math.max(0, cancelledAt - cancelStartMs)
    assert.ok(
      cancelLatencyMs < 100,
      `expected cancel dispatch in <100ms while 5s eval & 5s watch block, got ${cancelLatencyMs.toFixed(1)}ms`,
    )
    assert.equal(cancelledIds.length, 1)

    // 3. While eval (5s), MCP watch (5s), AND cancel grace window (5s) are ALL blocked,
    //    outbox delivery must still execute in <100ms on its dedicated lane.
    const rawDb = new DatabaseSync(dbPath)
    try {
      rawDb
        .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
        .run(
          midTurnTicketId,
          JSON.stringify({ source: 'webhook_out', thread: 'out-1' }),
          'Immediate notification during slow turn',
          now,
        )
    } finally {
      rawDb.close()
    }
    // Directly invoke a Hub mutation that calls kick() immediately.
    hub.recordDecision({ kind: 'decided', topic: 'wake', quote: 'wake outbox', by: 'alice' })
    const outboxStartMs = performance.now()
    const outboxSentAt = await outboxSent.promise
    const outboxLatencyMs = Math.max(0, outboxSentAt - outboxStartMs)
    assert.ok(
      outboxLatencyMs < 100,
      `expected outbox delivery in <100ms while eval, watch, and cancel block, got ${outboxLatencyMs.toFixed(1)}ms`,
    )
    assert.equal(outboxDelivered[0].body, 'Immediate notification during slow turn')

    // Release all three 5-second blockers and confirm drain() and close() settle cleanly.
    releaseCancel.resolve()
    releaseEval.resolve()
    releaseWatch.resolve()
    await hub.drain({ untilRunning: true })
    for (const id of [...runningAssignments]) {
      runningAssignments.delete(id)
      events?.ended(id, { reason: 'turn_end' })
    }
    await hub.drain()
  } finally {
    releaseCancel.resolve()
    releaseEval.resolve()
    releaseWatch.resolve()
    await hub.close()
  }
})

test('execution lanes: kick coalesces wake signals while outbox lane is busy without dropping follow-up work', async () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000
  const firstSendStarted = deferred<void>()
  const releaseFirstSend = deferred<void>()
  const sentBodies: string[] = []

  const slowOutboxSource: Source<any> = {
    name: 'slow_out',
    translate: () => ({ kind: 'filtered', reason: 'unhandled' }),
    resolveArtifact: () => null,
    async send(_address, body) {
      sentBodies.push(body)
      if (sentBodies.length === 1) {
        firstSendStarted.resolve()
        await releaseFirstSend.promise
      }
    },
  }

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [slowOutboxSource],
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
    now: () => now,
  })

  try {
    // Enqueue first outbox row and kick via recordDecision (no start() timer!).
    const wDb1 = new DatabaseSync(dbPath)
    wDb1
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(null, JSON.stringify({ source: 'slow_out', thread: 't1' }), 'msg-1', now)
    wDb1.close()

    hub.recordDecision({ kind: 'decided', topic: 'coalesce-1', quote: 'kick-1', by: 'alice' })
    await firstSendStarted.promise
    assert.deepEqual(sentBodies, ['msg-1'])

    // While outbox lane is actively blocked on msg-1, enqueue msg-2 and call kick().
    const wDb2 = new DatabaseSync(dbPath)
    wDb2
      .prepare('INSERT INTO outbox (ticket_id, address, body, next_at) VALUES (?, ?, ?, ?)')
      .run(null, JSON.stringify({ source: 'slow_out', thread: 't1' }), 'msg-2', now)
    wDb2.close()
    hub.recordDecision({ kind: 'decided', topic: 'coalesce-2', quote: 'kick-2', by: 'alice' })

    // Release msg-1 -> coalesced dirty flag must immediately run follow-up pass for msg-2 (no timer, no manual drain).
    releaseFirstSend.resolve()
    await waitUntil(() => sentBodies.length === 2, 1_000)
    assert.deepEqual(sentBodies, ['msg-1', 'msg-2'])
  } finally {
    releaseFirstSend.resolve()
    await hub.close()
  }
})

test('execution lanes: claimNextEffect enforces leases, runs concurrently up to cap, releases lease on unexpected error, and yields to human priority', async () => {
  const dbPath = tempDbPath()
  const db = openStore(dbPath)
  const now = 1_700_000_000_000

  try {
    const c: Ctx = {
      db,
      now: () => now,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING, effectConcurrency: 3 },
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

    // 1. Human priority yield check: background effect must yield when an unclaimed human effect exists.
    insertEffect(db, 'slow_bg', { n: 1 }, now, EFFECT_PRIORITY.background)
    insertEffect(db, 'fast_human', { n: 1 }, now, EFFECT_PRIORITY.human)

    const yieldRes = claimNextEffect(
      c,
      { slow_bg: async () => {} },
      { excludeKinds: ['fast_human'], respectHumanPriority: true },
    )
    assert.equal(yieldRes.kind, 'yielded_to_human')
    const yieldJournal = db
      .prepare("SELECT kind FROM journal WHERE kind = 'effect.yielded_to_human'")
      .all()
    assert.equal(yieldJournal.length, 1)

    // Clear the two test rows before concurrency test.
    db.prepare('DELETE FROM effect').run()

    // 2. Concurrent claim + lease isolation: 5 effects claimed up to concurrency 3 never double-execute.
    const ids: number[] = []
    for (let i = 0; i < 5; i++) {
      ids.push(insertEffect(db, 'work', { i }, now, EFFECT_PRIORITY.normal))
    }

    let inFlight = 0
    let peakInFlight = 0
    const executedCounts = new Map<number, number>()
    const gate = deferred<void>()
    const threeStarted = deferred<void>()

    const handlers = {
      async work(_ctx: Ctx, payload: { i: number }) {
        inFlight++
        if (inFlight > peakInFlight) peakInFlight = inFlight
        executedCounts.set(payload.i, (executedCounts.get(payload.i) ?? 0) + 1)
        if (inFlight === 3) threeStarted.resolve()
        await gate.promise
        inFlight--
      },
    }

    const active: Promise<void>[] = []
    for (let slot = 0; slot < 3; slot++) {
      const claimed = claimNextEffect(c, handlers)
      assert.equal(claimed.kind, 'claimed')
      if (claimed.kind === 'claimed') {
        active.push(claimed.work.run())
      }
    }
    await threeStarted.promise
    assert.equal(peakInFlight, 3, '3 effects must execute concurrently')
    // Remaining unclaimed due effects must be exactly 2 (3 are leased).
    assert.equal(listDueEffects(db, now).length, 2)

    gate.resolve()
    await Promise.all(active)

    // Finish remaining 2.
    for (let slot = 0; slot < 2; slot++) {
      const claimed = claimNextEffect(c, handlers)
      assert.equal(claimed.kind, 'claimed')
      if (claimed.kind === 'claimed') await claimed.work.run()
    }
    assert.equal(listDueEffects(db, now).length, 0)
    for (let i = 0; i < 5; i++) {
      assert.equal(executedCounts.get(i), 1, `effect ${i} must execute exactly once`)
    }

    // 3. Unexpected error before settlement releases claim lease so the effect is immediately re-claimable.
    const brokenId = insertEffect(db, 'boom', { x: 1 }, now, EFFECT_PRIORITY.normal)
    const claimedBroken = claimNextEffect(
      c,
      {
        async boom() {
          throw Object.assign(new Error('handler failure'), { transient: false })
        },
      },
      {
        onGiveUp: {
          boom() {
            throw new Error('unexpected error inside onGiveUp transaction')
          },
        },
      },
    )
    assert.equal(claimedBroken.kind, 'claimed')
    assert.equal(listDueEffects(db, now).length, 0, 'effect must be leased while active')
    if (claimedBroken.kind === 'claimed') {
      await assert.rejects(() => claimedBroken.work.run(), /unexpected error inside onGiveUp/)
    }
    const afterRelease = listDueEffects(db, now)
    assert.equal(
      afterRelease.length,
      1,
      'unexpected error must release effect claim lease in finally',
    )
    assert.equal(afterRelease[0].id, brokenId)
  } finally {
    db.close()
  }
})

test('execution lanes: pollDueWatches bounds per-watch concurrency, enforces per-call timeout, and wakes Hub via kick', async () => {
  const dbPath = tempDbPath()
  const db = openStore(dbPath)
  const now = 1_700_000_000_000

  try {
    // Create 6 due watches: 1 hangs forever (must time out), 1 triggers a notice, 4 complete after 35ms.
    for (let i = 0; i < 6; i++) {
      insertExternalWatch(db, {
        id: `wch_conc_${i}`,
        ownerKind: 'user',
        ownerId: 'alice',
        target: { kind: 'main' },
        integrationId: 'mcp-test',
        mode: 'mcp_poll',
        label: `Watch ${i}`,
        spec: {
          tool: i === 5 ? 'hang_tool' : i === 1 ? 'trigger_tool' : 'ok_tool',
          arguments: { i },
          condition: 'equals',
          expected: 'HIT',
        },
        triggerMode: 'once',
        status: 'active',
        intervalSec: 60,
        nextPollAt: now - 1_000,
        createdBy: 'alice',
        createdAt: now - 5_000,
      })
    }

    let inFlight = 0
    let peakInFlight = 0
    const integrations = makeFakeIntegrations(async (_integrationId, toolName) => {
      if (toolName === 'hang_tool') {
        await new Promise(() => {}) // never resolves — must be cut off by timeoutMs
      }
      inFlight++
      if (inFlight > peakInFlight) peakInFlight = inFlight
      try {
        await new Promise((r) => setTimeout(r, 35))
        if (toolName === 'trigger_tool') {
          return {
            content: [{ type: 'text', text: 'HIT' }],
            rawText: 'HIT',
            isError: false,
            truncated: false,
          }
        }
        return {
          content: [{ type: 'text', text: 'MISS' }],
          rawText: 'MISS',
          isError: false,
          truncated: false,
        }
      } finally {
        inFlight--
      }
    })

    let kickCount = 0
    const c: Ctx = {
      db,
      now: () => now,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING, watchConcurrency: 3, watchTimeoutMs: 80 },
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
      integrations,
    }

    const start = performance.now()
    const res = await pollDueWatches(c, { kick: () => void kickCount++ })
    const elapsed = performance.now() - start

    assert.equal(res.checked, 6)
    assert.equal(res.triggered, 1)
    assert.equal(res.errors, 1)
    assert.equal(peakInFlight, 3, 'pollDueWatches must bound concurrency to watchConcurrency=3')
    assert.ok(
      elapsed < 400,
      `bounded concurrent poll with 80ms timeout should finish quickly, took ${elapsed.toFixed(1)}ms`,
    )
    assert.ok(kickCount >= 1, 'triggered watch must notify Hub via kick')

    const timedOutWatch = getExternalWatchById(db, 'wch_conc_5')
    assert.ok(
      timedOutWatch?.lastError?.includes('timed out'),
      `expected timeout error recorded, got ${timedOutWatch?.lastError}`,
    )
    const triggeredWatch = getExternalWatchById(db, 'wch_conc_1')
    assert.equal(triggeredWatch?.status, 'triggered')
  } finally {
    db.close()
  }
})

test('execution lanes: hub.yaml timing parses effect_concurrency, watch_concurrency, outbox_concurrency, and watch_timeout_ms with validation', () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-lane-cfg-'))
  const validPath = join(dir, 'hub.yaml')
  writeFileSync(
    validPath,
    [
      'admin:',
      '  login: alice',
      'timing:',
      '  effect_concurrency: 6',
      '  watch_concurrency: 3',
      '  outbox_concurrency: 5',
      '  watch_timeout_ms: 8000',
    ].join('\n'),
  )
  const cfg = loadHubConfig(validPath, {})
  assert.equal(cfg.timing?.effectConcurrency, 6)
  assert.equal(cfg.timing?.watchConcurrency, 3)
  assert.equal(cfg.timing?.outboxConcurrency, 5)
  assert.equal(cfg.timing?.watchTimeoutMs, 8_000)

  const badEffect = join(dir, 'bad-effect.yaml')
  writeFileSync(badEffect, 'admin:\n  login: alice\ntiming:\n  effect_concurrency: 0\n')
  assert.throws(() => loadHubConfig(badEffect, {}), /effect_concurrency/)

  const badWatch = join(dir, 'bad-watch.yaml')
  writeFileSync(badWatch, 'admin:\n  login: alice\ntiming:\n  watch_concurrency: -1\n')
  assert.throws(() => loadHubConfig(badWatch, {}), /watch_concurrency/)

  const badOutbox = join(dir, 'bad-outbox.yaml')
  writeFileSync(badOutbox, 'admin:\n  login: alice\ntiming:\n  outbox_concurrency: 0\n')
  assert.throws(() => loadHubConfig(badOutbox, {}), /outbox_concurrency/)

  const badTimeout = join(dir, 'bad-timeout.yaml')
  writeFileSync(badTimeout, 'admin:\n  login: alice\ntiming:\n  watch_timeout_ms: 0\n')
  assert.throws(() => loadHubConfig(badTimeout, {}), /watch_timeout_ms/)
})

test('execution lanes: active effect lease heartbeat renews SQLite lease past effectLeaseMs and prevents re-claim', async () => {
  const db = openStore(':memory:')
  let now = 1_700_000_000_000

  try {
    const c: Ctx = {
      db,
      now: () => now,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING, effectLeaseMs: 60 },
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

    const effectId = insertEffect(
      db,
      'hook',
      { runId: 'hr_long', cwd: '/tmp/proj' },
      now,
      EFFECT_PRIORITY.normal,
    )
    const started = deferred<void>()
    const finish = deferred<void>()
    let runs = 0

    const handlers = {
      async hook() {
        runs++
        started.resolve()
        await finish.promise
      },
    }

    const claimed = claimNextEffect(c, handlers)
    assert.equal(claimed.kind, 'claimed')
    if (claimed.kind !== 'claimed') return

    const initialRow = db
      .prepare('SELECT claim_id, claim_lease_until FROM effect WHERE id = ?')
      .get(effectId) as { claim_id: string | null; claim_lease_until: number | null }
    assert.equal(initialRow.claim_id, claimed.work.claimId)
    assert.equal(initialRow.claim_lease_until, now + 60)

    const running = claimed.work.run()
    await started.promise

    const readLease = () =>
      db.prepare('SELECT claim_id, claim_lease_until FROM effect WHERE id = ?').get(effectId) as {
        claim_id: string | null
        claim_lease_until: number | null
      }

    // Advance virtual clock beyond the original 60ms lease and poll until the 20ms heartbeat renews it.
    now += 35
    await waitUntil(() => {
      const row = readLease()
      return (
        typeof row.claim_lease_until === 'number' &&
        row.claim_lease_until > initialRow.claim_lease_until!
      )
    }, 2_000)
    const midLease = readLease().claim_lease_until!
    now += 40 // Total elapsed = 75ms > original 60ms lease.
    await waitUntil(() => {
      const row = readLease()
      return (
        typeof row.claim_lease_until === 'number' &&
        row.claim_lease_until > midLease &&
        row.claim_lease_until > now
      )
    }, 2_000)

    const renewedRow = readLease()
    assert.equal(renewedRow.claim_id, claimed.work.claimId)
    assert.ok(
      typeof renewedRow.claim_lease_until === 'number' &&
        renewedRow.claim_lease_until > initialRow.claim_lease_until! &&
        renewedRow.claim_lease_until > now,
      `expected heartbeat to extend lease past ${now} (initial ${initialRow.claim_lease_until}), got ${renewedRow.claim_lease_until}`,
    )

    // Effect must NOT appear due or be re-claimed while still executing.
    assert.equal(listDueEffects(db, now).length, 0)
    assert.equal(claimNextEffect(c, handlers).kind, 'none')

    finish.resolve()
    await running
    assert.equal(runs, 1)

    const settledRow = db
      .prepare('SELECT done, claim_id, claim_lease_until FROM effect WHERE id = ?')
      .get(effectId) as { done: number; claim_id: string | null; claim_lease_until: number | null }
    assert.equal(settledRow.done, 1)
    assert.equal(settledRow.claim_id, null)
    assert.equal(settledRow.claim_lease_until, null)
  } finally {
    db.close()
  }
})

test('effect lease heartbeat clamps interval below tiny <=10ms leases', async () => {
  const db = openStore(':memory:')
  try {
    let now = 2_000_000_000_000
    const leaseMs = 9
    const c: Ctx = {
      db,
      now: () => now,
      sources: new Map(),
      allowlist: ['alice'],
      settings: { ...DEFAULT_SETTINGS },
      roles: [],
      projects: [],
      timing: { ...DEFAULT_TIMING, effectLeaseMs: leaseMs },
      rules: [],
      policyVersion: 'v1',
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

    const effectId = insertEffect(
      db,
      'hook',
      { runId: 'hr_tiny', cwd: '/tmp/proj-tiny' },
      now,
      EFFECT_PRIORITY.normal,
    )
    const started = deferred<void>()
    const finish = deferred<void>()
    const handlers = {
      async hook() {
        started.resolve()
        await finish.promise
      },
    }

    const claimed = claimNextEffect(c, handlers)
    assert.equal(claimed.kind, 'claimed')
    if (claimed.kind !== 'claimed') return

    const readLease = () =>
      db.prepare('SELECT claim_lease_until FROM effect WHERE id = ?').get(effectId) as {
        claim_lease_until: number | null
      }

    const initialLease = readLease().claim_lease_until!
    assert.equal(initialLease, now + leaseMs)

    const running = claimed.work.run()
    await started.promise

    now += leaseMs + 5
    await waitUntil(() => {
      const lease = readLease().claim_lease_until
      return typeof lease === 'number' && lease > now
    }, 2_000)

    assert.equal(listDueEffects(db, now).length, 0)

    finish.resolve()
    await running
  } finally {
    db.close()
  }
})
