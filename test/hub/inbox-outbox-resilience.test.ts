// Tests for P4: Inbox-Outbox scheduling resilience, priority & FIFO yield, rolling relay rate limit,
// sameOrigin grouping, external-plugin intermediate failure suppression, effect claim leases,
// restart claim reclamation, and low-frequency backstop reconciliation.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { DatabaseSync } from 'node:sqlite'
import type { Source, SourceEvent } from '../../src/domain/source.ts'
import type { ChannelAddress } from '../../src/domain/trigger.ts'
import { DEFAULT_SETTINGS, DEFAULT_TIMING } from '../../src/config/defaults.ts'
import { openHub } from '../../src/hub/hub.ts'
import { claimNextEffect, runEffects } from '../../src/hub/engine/effects.ts'
import { listTicketChannelsByIds } from '../../src/hub/repos/tickets.ts'
import {
  BACKSTOP_GRACE_MS,
  MAX_BACKSTOP_RETRIES,
  relayOriginKey,
  sweepRelayBackstop,
} from '../../src/hub/engine/reports.ts'
import {
  EFFECT_PRIORITY,
  claimEffects,
  insertEffect,
  listDueEffects,
} from '../../src/hub/repos/effects.ts'
import { insertReport } from '../../src/hub/repos/assignments.ts'
import { getState, setStateJson } from '../../src/hub/repos/kv.ts'
import { openStore } from '../../src/hub/store/db.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'
import type {
  Candidate,
  MainSession,
  RelayCard,
  Route,
} from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { defaultClientSources, ScriptedAgent, tempDbPath } from '../support/fakes.ts'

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

function feishuEvent(e: {
  integrationId: string
  id: string
  chatId: string
  threadId: string
  text: string
}): SourceEvent {
  return { source: 'feishu', ...e } as SourceEvent
}

function makeFakePluginSource(sent: { address: ChannelAddress; body: string }[]): Source<any> {
  return {
    name: 'feishu',
    translate(event: {
      id: string
      chatId: string
      threadId: string
      integrationId: string
      text: string
      actor?: string
    }) {
      return {
        kind: 'trigger',
        trigger: {
          id: `feishu:${event.id}`,
          source: 'feishu',
          kind: 'message',
          threadId: `feishu:${event.integrationId}:${event.chatId}:${event.threadId}`,
          threadUrl: `feishu://${event.chatId}/${event.threadId}`,
          guidance: 'Reply in thread.',
          actor: { login: event.actor ?? 'alice', human: true },
          addressed: 'direct',
          text: event.text,
          channel: {
            source: 'feishu',
            integrationId: event.integrationId,
            pluginAddress: { chatId: event.chatId, threadId: event.threadId },
          },
          meta: {},
        },
      }
    },
    resolveArtifact: () => null,
    async send(address: ChannelAddress, body: string) {
      sent.push({ address, body })
      return { externalMessageId: `om_out_${sent.length}` }
    },
  }
}

test('P4: human priority runs ahead of background and yields mid-drain on new human arrival', async () => {
  const dbPath = tempDbPath()
  const db = openStore(dbPath)
  const now = 1_700_000_000_000
  const order: string[] = []
  const c: Ctx = {
    db,
    now: () => now,
    allowlist: ['alice'],
    roles: [],
    projects: [],
    rules: [],
    policyVersion: 'v1',
    settings: DEFAULT_SETTINGS,
    timing: { ...DEFAULT_TIMING },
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

  insertEffect(db, 'probe', { label: 'bg-1' }, now, EFFECT_PRIORITY.background)
  insertEffect(db, 'probe', { label: 'human-1' }, now, EFFECT_PRIORITY.human)

  const handlers = {
    async probe(_ctx: Ctx, payload: { label: string }) {
      order.push(payload.label)
      if (payload.label === 'human-1') {
        // Simulate a second human message arriving while the first is executing.
        insertEffect(db, 'probe', { label: 'human-2' }, now, EFFECT_PRIORITY.human)
      }
    },
  }

  const firstPass = await runEffects(c, handlers)
  assert.equal(firstPass, true)
  assert.deepEqual(order, ['human-1'])

  const yielded = db
    .prepare("SELECT kind FROM journal WHERE kind = 'effect.yielded_to_human'")
    .all() as { kind: string }[]
  assert.equal(
    yielded.length,
    1,
    'background effect must yield when a new human effect arrives mid-drain',
  )

  const secondPass = await runEffects(c, handlers)
  assert.equal(secondPass, true)
  assert.deepEqual(order, ['human-1', 'human-2', 'bg-1'])

  db.close()
})

test('P4: runEffects records single-effect failure backoff and releases claim lease on unexpected errors', async () => {
  const dbPath = tempDbPath()
  const db = openStore(dbPath)
  const now = 1_700_000_000_000
  const c: Ctx = {
    db,
    now: () => now,
    allowlist: ['alice'],
    roles: [],
    projects: [],
    rules: [],
    policyVersion: 'v1',
    settings: DEFAULT_SETTINGS,
    timing: { ...DEFAULT_TIMING },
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

  try {
    // 1. Transient failure backs off, increments attempts, clears lease, and journals effect.failed.
    const flakyId = insertEffect(db, 'flaky', { ticketId: 'T-FAIL-1' }, now, EFFECT_PRIORITY.normal)
    const ran = await runEffects(c, {
      async flaky() {
        throw new Error('transient network timeout')
      },
    })
    assert.equal(ran, true)
    assert.equal(listDueEffects(db, now).length, 0, 'failed effect must be backed off from now')

    const failedRow = db
      .prepare('SELECT done, attempts, next_at, last_error, claim_id FROM effect WHERE id = ?')
      .get(flakyId) as {
      done: number
      attempts: number
      next_at: number
      last_error: string | null
      claim_id: string | null
    }
    assert.equal(failedRow.done, 0)
    assert.equal(failedRow.attempts, 1)
    assert.equal(failedRow.next_at, now + 2_000)
    assert.match(failedRow.last_error ?? '', /transient network timeout/)
    assert.equal(failedRow.claim_id, null)
    assert.equal(
      listDueEffects(db, now + 2_000).length,
      1,
      'backed-off effect must become due once backoff elapses',
    )

    const failedJournal = db
      .prepare("SELECT ref, ticket_id, data FROM journal WHERE kind = 'effect.failed'")
      .all() as { ref: string | null; ticket_id: string | null; data: string }[]
    assert.equal(failedJournal.length, 1)
    assert.equal(failedJournal[0].ref, String(flakyId))
    assert.equal(failedJournal[0].ticket_id, 'T-FAIL-1')
    assert.equal((JSON.parse(failedJournal[0].data) as { attempts: number }).attempts, 1)

    // 2. Unexpected error before settlement (e.g. inside onGiveUp) releases claim lease in finally.
    db.prepare('DELETE FROM effect').run()
    const brokenId = insertEffect(db, 'boom', { x: 1 }, now, EFFECT_PRIORITY.normal)
    await assert.rejects(
      () =>
        runEffects(
          c,
          {
            async boom() {
              throw Object.assign(new Error('fatal boom'), { transient: false })
            },
          },
          undefined,
          {
            boom() {
              throw new Error('unexpected error inside onGiveUp transaction')
            },
          },
        ),
      /unexpected error inside onGiveUp/,
    )

    const afterRelease = listDueEffects(db, now)
    assert.equal(
      afterRelease.length,
      1,
      'unexpected error must release effect claim lease so the row is immediately re-claimable',
    )
    assert.equal(afterRelease[0].id, brokenId)
    const releasedRow = db
      .prepare('SELECT claim_id, claim_lease_until FROM effect WHERE id = ?')
      .get(brokenId) as { claim_id: string | null; claim_lease_until: number | null }
    assert.equal(releasedRow.claim_id, null)
    assert.equal(releasedRow.claim_lease_until, null)
  } finally {
    db.close()
  }
})

test('P4: rolling 60s relay rate limit defers excess non-urgent relays, bumps deadline floor, and lets urgent bypass', async () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const deliveredSingles: RelayCard[] = []
  let engine!: SessionEngine

  const session: MainSession = {
    bind(e) {
      engine = e
    },
    async route(candidates: Candidate[]): Promise<Route[]> {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    async relay(card) {
      deliveredSingles.push(card)
      engine.deliver(card.reportId, `Relayed ${card.ticketId}`)
    },
  }

  const agent = new ScriptedAgent((ctx) => {
    let text = ctx.prompt
    if (ctx.contextFile) {
      try {
        text += ' ' + readFileSync(ctx.contextFile, 'utf8')
      } catch {}
    }
    if (text.includes('URGENT_FLAG')) {
      return [{ type: 'report', status: 'waiting', summary: 'Need confirmation now.' }]
    }
    return [{ type: 'report', status: 'ready', summary: 'Normal completion.' }]
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: new Runner({ agent, workRoot: `${dbPath}.work` }),
    timing: {
      relayWaitMs: 30_000,
      relayBatchWindowMs: 0,
      relayRateLimitWindowMs: 60_000,
      relayRateLimitMax: 2,
    },
    now: () => now,
  })
  try {
    hub.receive(guiMsg('rl-1', 'first normal'))
    await hub.drain()
    now += 1_000
    hub.receive(guiMsg('rl-2', 'second normal'))
    await hub.drain()
    assert.equal(deliveredSingles.length, 2)

    // 3rd normal completion inside the 60s window must be rate-limited & deadline bumped.
    now += 1_000
    hub.receive(guiMsg('rl-3', 'third normal'))
    await hub.drain()
    assert.equal(deliveredSingles.length, 2, '3rd non-urgent relay must be deferred by rate limit')

    const ro = new DatabaseSync(dbPath, { readOnly: true })
    try {
      const rlJournal = ro
        .prepare("SELECT data FROM journal WHERE kind = 'relay.rate_limited'")
        .all() as { data: string }[]
      assert.equal(rlJournal.length, 1)
      const deferredInfo = JSON.parse(rlJournal[0].data) as { deferUntil: number }
      const expectedDefer = 1_700_000_000_000 + 60_000
      assert.equal(deferredInfo.deferUntil, expectedDefer)

      const deadlineRow = ro
        .prepare(
          "SELECT next_at FROM effect WHERE kind = 'relay_deadline' AND done = 0 ORDER BY id DESC LIMIT 1",
        )
        .get() as { next_at: number } | undefined
      assert.ok(deadlineRow, 'relay_deadline must still be pending')
      assert.ok(
        deadlineRow.next_at >= expectedDefer + 30_000,
        `expected relay_deadline >= ${expectedDefer + 30_000}, got ${deadlineRow.next_at}`,
      )
    } finally {
      ro.close()
    }

    // Urgent report bypasses the exhausted rate-limit window immediately.
    now += 1_000
    hub.receive(guiMsg('rl-u1', 'URGENT_FLAG need human input'))
    await hub.drain()
    assert.equal(deliveredSingles.length, 3)
    assert.equal(deliveredSingles[2].status, 'waiting')

    // Once the rolling 60s window expires, the deferred 3rd normal relay delivers.
    now = 1_700_000_060_000
    await hub.drain()
    assert.equal(deliveredSingles.length, 4)
    assert.equal(deliveredSingles[3].status, 'ready')
  } finally {
    await hub.close()
  }
})

test('P4: sameOrigin groups plugin relays by chat/thread and groups distinct GUI ticket threads under gui:main', async () => {
  assert.equal(relayOriginKey({ source: 'gui', thread: 'gui:t1' }), 'gui:main')
  assert.equal(relayOriginKey({ source: 'gui', thread: 'gui:t2' }), 'gui:main')
  assert.equal(relayOriginKey({ source: 'cli', thread: 'cli:t1' }), 'cli:inbox')
  assert.equal(
    relayOriginKey({ source: 'github', repo: 'acme/app', issue: 42 }),
    'github:acme/app#42',
  )
  assert.equal(
    relayOriginKey({
      source: 'feishu',
      integrationId: 'fs1',
      pluginAddress: { chatId: 'cA', threadId: 't1' },
    }),
    'feishu:fs1:cA:t1',
  )
  assert.notEqual(
    relayOriginKey({
      source: 'feishu',
      integrationId: 'fs1',
      pluginAddress: { chatId: 'cA', threadId: 't1' },
    }),
    relayOriginKey({
      source: 'feishu',
      integrationId: 'fs1',
      pluginAddress: { chatId: 'cB', threadId: 't2' },
    }),
  )

  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const sent: { address: ChannelAddress; body: string }[] = []
  const pluginSrc = makeFakePluginSource(sent)
  const singles: RelayCard[] = []
  const batches: RelayCard[][] = []
  let engine!: SessionEngine

  const session: MainSession = {
    bind(e) {
      engine = e
    },
    async route(candidates: Candidate[]): Promise<Route[]> {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    async relay(card) {
      singles.push(card)
      engine.deliver(card.reportId, `Single ${card.ticketId}`)
    },
    async relayBatch(cards) {
      batches.push(cards)
      engine.deliverBatch!({
        summary: `Batch of ${cards.length}`,
        items: cards.map((c) => ({ reportId: c.reportId, summary: `Item ${c.ticketId}` })),
      })
    },
  }

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    resolveDynamicSource: (name, integrationId) =>
      name === 'feishu' && integrationId === 'fs1' ? pluginSrc : undefined,
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }]),
      workRoot: `${dbPath}.work`,
    }),
    timing: { relayWaitMs: 60_000, relayBatchWindowMs: 5_000 },
    now: () => now,
  })
  try {
    // 2 completions from feishu chat A + 1 completion from feishu chat B in the same window.
    hub.receive(
      feishuEvent({ integrationId: 'fs1', id: '1', chatId: 'chatA', threadId: 't1', text: 'a1' }),
    )
    hub.receive(
      feishuEvent({ integrationId: 'fs1', id: '2', chatId: 'chatA', threadId: 't1', text: 'a2' }),
    )
    hub.receive(
      feishuEvent({ integrationId: 'fs1', id: '3', chatId: 'chatB', threadId: 't9', text: 'b1' }),
    )
    await hub.drain()
    now += 6_000
    await hub.drain()

    assert.equal(batches.length, 1, 'chatA x2 must batch together')
    assert.equal(batches[0].length, 2)
    assert.equal(singles.length, 1, 'chatB x1 must be delivered separately')

    // 2 GUI completions with distinct thread ids still batch together under gui:main.
    batches.length = 0
    singles.length = 0
    hub.receive(guiMsg('g-1', 'gui task 1'))
    hub.receive(guiMsg('g-2', 'gui task 2'))
    await hub.drain()
    now += 6_000
    await hub.drain()

    assert.equal(batches.length, 1, 'distinct GUI ticket threads must batch under gui:main')
    assert.equal(batches[0].length, 2)
    assert.equal(singles.length, 0)
  } finally {
    await hub.close()
  }
})

test('P4: external plugin suppresses intermediate retriedOnFailure reply at attempt 3 while still sending final give-up', async () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const sent: { address: ChannelAddress; body: string }[] = []
  const pluginSrc = makeFakePluginSource(sent)
  const agent = new ScriptedAgent((_ctx, n) => [
    { type: 'error', message: `transient boom ${n}`, kind: 'transient' },
  ])

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    resolveDynamicSource: (name, integrationId) =>
      name === 'feishu' && integrationId === 'fs1' ? pluginSrc : undefined,
    mainSession: {
      async route(candidates) {
        return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
      },
    },
    executor: new Runner({ agent, workRoot: `${dbPath}.work` }),
    timing: { retryBaseMs: 1_000, retryMaxMs: 1_000 },
    now: () => now,
  })
  try {
    hub.receive(
      feishuEvent({
        integrationId: 'fs1',
        id: 'retry-1',
        chatId: 'chatR',
        threadId: 'tr1',
        text: 'do work',
      }),
    )
    await hub.drain()

    // Drive through attempt 3 (attempts 1, 2, 3 all fail transiently).
    for (let i = 0; i < 3; i++) {
      now += 2_000
      await hub.drain()
    }
    assert.equal(
      sent.some((m) => /failed 3 times in a row/.test(m.body)),
      false,
      'external plugin channel must suppress attempt-3 retriedOnFailure noise',
    )

    const ro = new DatabaseSync(dbPath, { readOnly: true })
    try {
      const suppressed = ro
        .prepare(
          "SELECT data FROM journal WHERE kind = 'retry.scheduled' AND json_extract(data, '$.attempt') = 3",
        )
        .get() as { data: string } | undefined
      assert.ok(suppressed)
      const parsed = JSON.parse(suppressed.data) as {
        notified: boolean
        retriedOnFailureSuppressed?: boolean
      }
      assert.equal(parsed.notified, false)
      assert.equal(parsed.retriedOnFailureSuppressed, true)
    } finally {
      ro.close()
    }

    // Drive remaining attempts until give-up (MAX_AGENT_ATTEMPTS = 10).
    for (let i = 0; i < 10; i++) {
      now += 2_000
      await hub.drain()
    }
    assert.ok(
      sent.some((m) => /Giving up after 10 failed attempts/.test(m.body)),
      'final give-up failure must still be delivered to external plugin channel',
    )
  } finally {
    await hub.close()
  }
})

test('P4: effect claim leases skip active claims, reclaim on restart, and backstop recovers orphaned relay_meta up to cap', async () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const db = openStore(dbPath)
  const effId = insertEffect(db, 'probe', { label: 'leased' }, now, EFFECT_PRIORITY.normal)
  const claimed = claimEffects(db, [effId], 'worker-1', now, now + 60_000)
  assert.deepEqual(claimed, [effId])
  assert.equal(listDueEffects(db, now).length, 0, 'active non-expired claim lease must hide effect')
  assert.equal(
    listDueEffects(db, now + 60_000).length,
    1,
    'expired claim lease must become due again',
  )
  db.close()

  // Reopen via Hub -> reconcile() reclaims the active claim and journals effect.claims_reclaimed.
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: {
      async route(candidates) {
        return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
      },
      async relay() {},
    },
    executor: new Runner({
      agent: new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }]),
      workRoot: `${dbPath}.work`,
    }),
    timing: { backstopIntervalMs: 5 * 60_000, relayWaitMs: 60_000 },
    now: () => now,
  })
  try {
    const ro = new DatabaseSync(dbPath, { readOnly: true })
    try {
      const reclaimed = ro
        .prepare("SELECT data FROM journal WHERE kind = 'effect.claims_reclaimed'")
        .get() as { data: string } | undefined
      assert.ok(reclaimed, 'reconcile must journal effect.claims_reclaimed')
      assert.equal((JSON.parse(reclaimed.data) as { count: number }).count, 1)
    } finally {
      ro.close()
    }
  } finally {
    await hub.close()
  }

  // Test sweepRelayBackstop recovery & MAX_BACKSTOP_RETRIES cap.
  const bDb = openStore(tempDbPath())
  try {
    bDb
      .prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, follows, phase, created_at) VALUES ('T-BS1', 'bs', '{}', ?, '[]', 'person/answer', ?)",
      )
      .run(JSON.stringify({ source: 'gui', thread: 'gui:bs1' }), now)
    bDb
      .prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, created_at) VALUES ('A-BS1', 'T-BS1', 'ended', 'work', 'p', ?)",
      )
      .run(now)
    const reportId = insertReport(bDb, {
      ticketId: 'T-BS1',
      assignmentId: 'A-BS1',
      status: 'waiting',
      data: { status: 'waiting', summary: 'Need input' },
      at: now,
    })
    setStateJson(bDb, `relay_meta:${reportId}`, {
      speaker: 'router',
      author: 'router',
      status: 'waiting',
      event: 'waiting',
      needsPerson: true,
      phaseHint: 'person/answer',
      rawText: 'Need input',
      emitMainCard: true,
    })

    const ctx: Ctx = {
      db: bDb,
      now: () => now,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING, relayWaitMs: 60_000 },
      sources: new Map(),
      mainSession: { route: async () => [], async relay() {} },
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

    // Within grace window: no recovery yet.
    assert.equal(sweepRelayBackstop(ctx), 0)

    // Past grace window: recovers orphaned relay_meta up to MAX_BACKSTOP_RETRIES.
    now += BACKSTOP_GRACE_MS + 1
    for (let attempt = 1; attempt <= MAX_BACKSTOP_RETRIES; attempt++) {
      assert.equal(sweepRelayBackstop(ctx), 1)
      const pending = bDb
        .prepare("SELECT id FROM effect WHERE done = 0 AND kind IN ('relay', 'relay_deadline')")
        .all() as { id: number }[]
      assert.equal(pending.length, 2, 'backstop must re-enqueue both relay and relay_deadline')
      // Simulate those effects disappearing again before the next sweep.
      bDb.prepare("DELETE FROM effect WHERE kind IN ('relay', 'relay_deadline')").run()
    }

    // Next sweep hits MAX_BACKSTOP_RETRIES -> gives up and clears relay_meta.
    assert.equal(sweepRelayBackstop(ctx), 0)
    assert.equal(getState(bDb, `relay_meta:${reportId}`), undefined)
    assert.equal(getState(bDb, `report_delivered:${reportId}`), '1')
    const gaveUp = bDb
      .prepare("SELECT kind FROM journal WHERE kind = 'backstop.gave_up'")
      .all() as { kind: string }[]
    assert.equal(gaveUp.length, 1)
  } finally {
    bDb.close()
  }
})

test('P4: runEffects pre-indexes 50 distinct-origin relays with at most one batched ticket-channel SQLite query', async () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000

  try {
    const count = 50
    const insertTicketStmt = db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, follows, phase, created_at) VALUES (?, ?, '{}', ?, '[]', 'working', ?)",
    )
    for (let i = 0; i < count; i++) {
      const ticketId = `T-DIST-${i}`
      insertTicketStmt.run(
        ticketId,
        `dist-${i}`,
        JSON.stringify({ source: 'github', repo: 'acme/app', issue: i + 1 }),
        now,
      )
      insertEffect(
        db,
        'relay',
        { reportId: i + 1, ticketId, enqueuedAt: now },
        now,
        EFFECT_PRIORITY.background,
      )
    }

    let ticketChannelQueries = 0
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      if (/\bFROM\s+ticket\b/i.test(sql) && /\bchannel\b/i.test(sql)) {
        ticketChannelQueries++
      }
      return origPrepare(sql)
    }) as typeof db.prepare

    const dispatched: string[] = []
    const c: Ctx = {
      db,
      now: () => now,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING },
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

    const ran = await runEffects(c, {
      async relay(_ctx, payload: { ticketId: string }) {
        dispatched.push(payload.ticketId)
      },
    })

    assert.equal(ran, true)
    assert.equal(dispatched.length, count)
    assert.equal(dispatched[0], 'T-DIST-0')
    assert.equal(dispatched[count - 1], `T-DIST-${count - 1}`)
    assert.ok(
      ticketChannelQueries <= 1,
      `expected at most 1 batched ticket-channel query for ${count} distinct-origin relays, got ${ticketChannelQueries}`,
    )
  } finally {
    db.close()
  }
})

test('P4: pre-indexed relay grouping preserves unknown fallback, batch ordering, and chunked ticket channel lookups', async () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000

  try {
    // 1. Chunked listTicketChannelsByIds (>400 unique IDs, duplicates, missing ID, malformed JSON).
    const insertTicketStmt = db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, follows, phase, created_at) VALUES (?, ?, '{}', ?, '[]', 'working', ?)",
    )
    const ids: string[] = []
    for (let i = 0; i < 450; i++) {
      const id = `T-CHUNK-${i}`
      insertTicketStmt.run(id, `c-${i}`, JSON.stringify({ source: 'gui', thread: `gui:${i}` }), now)
      ids.push(id)
    }
    // Add a ticket with malformed channel JSON and a duplicate + missing ID.
    insertTicketStmt.run('T-BAD-JSON', 'bad', '{not-valid-json', now)
    ids.push('T-BAD-JSON', 'T-MISSING', 'T-CHUNK-0')

    let chunkQueries = 0
    const origPrepare = db.prepare.bind(db)
    db.prepare = ((sql: string) => {
      if (/\bFROM\s+ticket\b/i.test(sql) && /\bchannel\b/i.test(sql)) {
        chunkQueries++
      }
      return origPrepare(sql)
    }) as typeof db.prepare

    const channelMap = listTicketChannelsByIds(db, ids)
    assert.equal(channelMap.size, 450)
    assert.equal(channelMap.get('T-CHUNK-0')?.source, 'gui')
    assert.equal(channelMap.get('T-CHUNK-449')?.thread, 'gui:449')
    assert.equal(channelMap.has('T-BAD-JSON'), false)
    assert.equal(channelMap.has('T-MISSING'), false)
    assert.equal(chunkQueries, 2, '452 unique IDs should execute 2 chunked IN queries')

    // 2. claimNextEffect batches missing-ticket / malformed-channel / missing-ticketId relays under 'unknown'
    //    using at most one batched channel query per call, while preserving ordering.
    insertTicketStmt.run(
      'T-FEISHU-1',
      'f-1',
      JSON.stringify({
        source: 'feishu',
        integrationId: 'fs1',
        pluginAddress: { chatId: 'c1', threadId: 'th1' },
      }),
      now,
    )
    insertTicketStmt.run(
      'T-FEISHU-2',
      'f-2',
      JSON.stringify({
        source: 'feishu',
        integrationId: 'fs1',
        pluginAddress: { chatId: 'c1', threadId: 'th1' },
      }),
      now,
    )

    const idUnknownMissingTicket = insertEffect(
      db,
      'relay',
      { reportId: 1, ticketId: 'T-NO-SUCH-TICKET', enqueuedAt: now },
      now,
      EFFECT_PRIORITY.normal,
    )
    const idFeishu1 = insertEffect(
      db,
      'relay',
      { reportId: 2, ticketId: 'T-FEISHU-1', enqueuedAt: now },
      now,
      EFFECT_PRIORITY.background,
    )
    const idUnknownBadJson = insertEffect(
      db,
      'relay',
      { reportId: 3, ticketId: 'T-BAD-JSON', enqueuedAt: now },
      now,
      EFFECT_PRIORITY.background,
    )
    const idFeishu2 = insertEffect(
      db,
      'relay',
      { reportId: 4, ticketId: 'T-FEISHU-2', enqueuedAt: now },
      now,
      EFFECT_PRIORITY.background,
    )
    const idUnknownNoTicketId = insertEffect(
      db,
      'relay',
      { reportId: 5, enqueuedAt: now },
      now,
      EFFECT_PRIORITY.background,
    )

    const c: Ctx = {
      db,
      now: () => now,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING },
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

    chunkQueries = 0
    const first = claimNextEffect(c, { relay: async () => {} })
    assert.equal(first.kind, 'claimed')
    if (first.kind === 'claimed') {
      assert.deepEqual(first.work.ids, [
        idUnknownMissingTicket,
        idUnknownBadJson,
        idUnknownNoTicketId,
      ])
    }
    assert.equal(chunkQueries, 1, 'first claimNextEffect call must run 1 batched channel query')

    chunkQueries = 0
    const second = claimNextEffect(c, { relay: async () => {} })
    assert.equal(second.kind, 'claimed')
    if (second.kind === 'claimed') {
      assert.deepEqual(second.work.ids, [idFeishu1, idFeishu2])
    }
    assert.equal(chunkQueries, 1, 'second claimNextEffect call must run 1 batched channel query')

    chunkQueries = 0
    const third = claimNextEffect(c, { relay: async () => {} })
    assert.equal(third.kind, 'none')
    assert.equal(chunkQueries, 0)
  } finally {
    db.close()
  }
})
