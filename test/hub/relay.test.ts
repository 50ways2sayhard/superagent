// Relay (§7.3): a worker's message reaches the person through the main session — a relay
// card offers the report, the session reads it with `report` and answers with `deliver`.
// When the session never delivers, the verbatim text still goes out at the deadline.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { openHub, type RoleConfig } from '../../src/hub/hub.ts'
import { isRelayMoot, runRelay, runRelayBatch } from '../../src/hub/engine/reports.ts'
import type {
  Candidate,
  MainSession,
  RelayCard,
  Route,
} from '../../src/hub/session/main-session.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import type { ReportContext, SessionEngine } from '../../src/hub/session/types.ts'
import { DEFAULT_SETTINGS } from '../../src/config/defaults.ts'
import { readConversationPage } from '../../src/hub/store/conversation.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  defaultClientSources,
  FakeGitHub,
  ScriptedAgent,
  issueComment,
  tempDbPath,
} from '../support/fakes.ts'
import type { AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'

// A session that accepts every candidate and answers relay cards through the bound
// tools, like the real session does: report() to read, deliver() to speak.
class RelaySession implements MainSession {
  engine!: SessionEngine
  seen: Candidate[] = []
  relays: RelayCard[] = []
  lastContext?: ReportContext | { error: string }
  onRelay?: (engine: SessionEngine, card: RelayCard) => void
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    this.seen.push(...candidates)
    return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
  }
  async relay(card: RelayCard): Promise<void> {
    this.relays.push(card)
    this.lastContext = this.engine.reportContext(card.reportId)
    this.onRelay?.(this.engine, card)
  }
}

const ready = (summary: string) => (): AgentEvent[] => [
  { type: 'text', text: 'working' },
  { type: 'report', status: 'ready', summary },
  { type: 'turn_end' },
]

function setup(session: MainSession, agent: ScriptedAgent) {
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: session,
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    // The verbatim fallback is due as soon as the relay is offered; which one speaks
    // first is decided by who calls deliver — the point of the flag.
    timing: { relayWaitMs: 0 },
  })
  return { hub, github, db: new DatabaseSync(dbPath) }
}

test("a worker's result reaches the user in the router's words", async () => {
  const session = new RelaySession()
  session.onRelay = (engine, card) => {
    const ctx = engine.reportContext(card.reportId)
    assert.ok(!('error' in ctx))
    if (!('error' in ctx)) assert.equal(ctx.summary, 'Fixed the parser')
    engine.deliver(card.reportId, `All done — the parser is fixed.`)
  }
  const { hub, github } = setup(session, new ScriptedAgent(ready('Fixed the parser')))

  hub.receive(issueComment({ body: '@superagent fix the parser bug' }))
  await hub.drain()

  assert.equal(session.relays.length, 1)
  assert.equal(session.relays[0].status, 'ready')
  assert.ok(github.comments.some((c) => c.body === 'All done — the parser is fixed.'))
  assert.ok(
    !github.comments.some((c) => c.body === 'Fixed the parser'),
    'the raw summary does not go out',
  )
  await hub.close()
})

test('when the session never delivers, the verbatim report goes out at the deadline', async () => {
  const session = new RelaySession() // relay() records but stays silent
  const { hub, github } = setup(session, new ScriptedAgent(ready('Fixed the parser')))

  hub.receive(issueComment({ body: '@superagent fix the parser bug' }))
  await hub.drain()

  assert.equal(session.relays.length, 1)
  assert.ok(github.comments.some((c) => c.body === 'Fixed the parser'))
  await hub.close()
})

test('deliver is idempotent: only the first answer reaches the user', async () => {
  const session = new RelaySession()
  let reportId = 0
  session.onRelay = (engine, card) => {
    reportId = card.reportId
    assert.deepEqual(engine.deliver(reportId, 'the router speaks'), { delivered: true })
  }
  const { hub, github } = setup(session, new ScriptedAgent(ready('Fixed the parser')))

  hub.receive(issueComment({ body: '@superagent fix the parser bug' }))
  await hub.drain()
  const again = session.engine.deliver(reportId, 'the router speaks twice')
  assert.equal(again.delivered, false)
  assert.equal(again.deduped, true)
  await hub.drain()

  assert.equal(github.comments.filter((c) => c.body === 'the router speaks').length, 1)
  assert.ok(!github.comments.some((c) => c.body === 'the router speaks twice'))
  await hub.close()
})

test('deliver with empty text keeps the worker quiet — no message, no fallback', async () => {
  const session = new RelaySession()
  session.onRelay = (engine, card) => void engine.deliver(card.reportId, '')
  const { hub, github } = setup(session, new ScriptedAgent(ready('Nothing worth saying')))

  hub.receive(issueComment({ body: '@superagent check the logs' }))
  await hub.drain()

  assert.ok(!github.comments.some((c) => c.body.includes('Nothing worth saying')))
  // Only the accept ack reached the thread.
  assert.equal(github.comments.length, 1)
  await hub.close()
})

const guiInstruct = (requestId: string, text: string): GuiEvent => ({
  source: 'gui',
  kind: 'instruct',
  requestId,
  login: 'alice',
  text,
})

test('Phase 2: Router relay deliver refines main taskCard.summary in-place without duplicates while keeping hasFullReport', async () => {
  const dbPath = tempDbPath()
  const longReport = [
    '# Full Pool Investigation',
    '',
    'Found a leak when reconnect races with drain.',
    '',
    '```ts',
    'pool.close()',
    '```',
    '',
    'Detailed benchmark logs and trace dumps. '.repeat(8),
  ].join('\n')

  const session = new RelaySession()
  session.onRelay = (engine, card) => {
    const ctx = engine.reportContext(card.reportId)
    assert.ok(!('error' in ctx))
    engine.deliver(card.reportId, '已定位并修复连接池重连竞态，附 PR #88 供审查。')
  }

  const roles: RoleConfig[] = [
    {
      name: 'coder',
      collaboration: 'solo',
      workers: ['w-coder'],
      prompt: 'Code.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    },
  ]
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const agent = new ScriptedAgent(() => [
    {
      type: 'report',
      status: 'ready',
      summary: longReport,
      deliverable: {
        title: 'Pool Race Fix',
        body: longReport,
        links: ['https://github.com/acme/repo/pull/88'],
      },
    },
  ])
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: new Runner({
      agents: { 'w-coder': agent },
      profiles,
      workRoot: tempDbPath() + '.work',
    }),
    roles,
    settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
    timing: { relayWaitMs: 60_000, relayBatchWindowMs: 0 },
  })
  try {
    hub.receive(guiInstruct('p2-refine-1', 'fix pool race'))
    await hub.drain()

    assert.equal(session.relays.length, 1)
    const db = new DatabaseSync(dbPath, { readOnly: true })
    try {
      const mainItems = readConversationPage(db, { to: 'main' }).items
      const roleCards = mainItems.filter((i) => i.taskCard && i.speaker === 'role')
      assert.equal(roleCards.length, 1, 'must emit exactly one refined taskCard in main')
      assert.equal(roleCards[0].speaker, 'role')
      assert.equal(roleCards[0].taskCard!.summary, '已定位并修复连接池重连竞态，附 PR #88 供审查。')
      assert.equal(
        roleCards[0].taskCard!.hasFullReport,
        true,
        'must preserve hasFullReport from full raw report',
      )
      assert.deepEqual(roleCards[0].taskCard!.links, ['https://github.com/acme/repo/pull/88'])
    } finally {
      db.close()
    }
  } finally {
    await hub.close()
  }
})

test('Phase 2: short-window relayBatchWindowMs aggregates concurrent completions into one taskCards digest while urgent waiting bypasses delay', async () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const batches: RelayCard[][] = []
  const singles: RelayCard[] = []
  let engine!: SessionEngine

  const batchSession: MainSession = {
    bind(e) {
      engine = e
    },
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    async relay(card) {
      singles.push(card)
      engine.deliver(card.reportId, `紧急确认：${card.ticketId} 需要决策`)
    },
    async relayBatch(cards) {
      batches.push(cards)
      const res = engine.deliverBatch!({
        summary: `刚刚完成了 ${cards.length} 项独立任务。`,
        items: cards.map((c, idx) => ({
          reportId: c.reportId,
          summary: `任务 #${idx + 1} (${c.ticketId}) 已完成精炼摘要`,
        })),
      })
      assert.equal(res.delivered.length, cards.length)
      assert.equal(res.deduped.length, 0)
      assert.equal(res.rejected.length, 0)
    },
  }

  let runCount = 0
  const agent = new ScriptedAgent((ctx) => {
    runCount += 1
    const rawContext = ctx.contextFile ? readFileSync(ctx.contextFile, 'utf8') : ''
    if (rawContext.includes('urgent-task')) {
      return [{ type: 'report', status: 'waiting', summary: 'Need API key choice right now.' }]
    }
    return [{ type: 'report', status: 'ready', summary: `Completed task run ${runCount} cleanly.` }]
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: batchSession,
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    timing: { relayWaitMs: 60_000, relayBatchWindowMs: 5_000 },
    now: () => now,
  })
  try {
    // Two concurrent normal tasks finish within the 5s window -> held for batching; urgent waiting task fires immediately!
    hub.receive(guiInstruct('p2-b1', 'normal task 1'))
    hub.receive(guiInstruct('p2-b2', 'normal task 2'))
    await hub.drain()
    hub.receive(guiInstruct('p2-u1', 'urgent-task needs answer'))
    await hub.drain()

    assert.equal(
      singles.length,
      1,
      'urgent waiting report must bypass relayBatchWindowMs immediately',
    )
    assert.equal(batches.length, 0, 'normal completions must wait until relayBatchWindowMs elapses')

    // Advance clock past the 5s window -> both normal relays fire together in one relayBatch call!
    now += 6_000
    await hub.drain()

    assert.equal(batches.length, 1, 'both normal reports must be batched into one relayBatch call')
    assert.equal(batches[0].length, 2)

    const db = new DatabaseSync(dbPath, { readOnly: true })
    try {
      const mainItems = readConversationPage(db, { to: 'main' }).items
      const digest = mainItems.find((i) => Array.isArray(i.taskCards) && i.taskCards.length === 2)
      assert.ok(
        digest,
        'main conversation must contain one aggregated digest entry with 2 taskCards',
      )
      assert.equal(digest!.speaker, 'router')
      assert.equal(digest!.text, '刚刚完成了 2 项独立任务。')
      assert.match(digest!.taskCards![0].summary, /任务 #1/)
      assert.match(digest!.taskCards![1].summary, /任务 #2/)
      assert.equal(digest!.taskCards![0].phase, 'ended')
    } finally {
      db.close()
    }
  } finally {
    await hub.close()
  }
})

test('Phase 2: silent relay falls back to deterministic taskCard in main at relay_deadline', async () => {
  const dbPath = tempDbPath()
  const silentSession = new RelaySession() // never calls deliver
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: silentSession,
    executor: new Runner({
      agent: new ScriptedAgent(ready('Deterministic fallback summary.')),
      workRoot: tempDbPath() + '.work',
    }),
    timing: { relayWaitMs: 0, relayBatchWindowMs: 0 },
  })
  try {
    hub.receive(guiInstruct('p2-fb-1', 'run fallback test'))
    await hub.drain()

    assert.equal(silentSession.relays.length, 1)
    const db = new DatabaseSync(dbPath, { readOnly: true })
    try {
      const mainItems = readConversationPage(db, { to: 'main' }).items
      const cards = mainItems.filter((i) => i.taskCard)
      assert.equal(cards.length, 1, 'fallback must emit exactly one deterministic taskCard')
      assert.equal(cards[0].taskCard!.summary, 'Deterministic fallback summary.')
    } finally {
      db.close()
    }
  } finally {
    await hub.close()
  }
})

test('solo task bypasses relayBatchWindowMs when no other concurrent work is running', async () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000
  const session = new RelaySession()
  session.onRelay = (engine, card) => {
    engine.deliver(card.reportId, 'Solo task done immediately.')
  }
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(ready('Solo result')),
      workRoot: tempDbPath() + '.work',
    }),
    timing: { relayWaitMs: 60_000, relayBatchWindowMs: 5_000 },
    now: () => now,
  })
  try {
    hub.receive(guiInstruct('solo-fast-1', 'run solo task'))
    await hub.drain()
    assert.equal(
      session.relays.length,
      1,
      'solo task must relay at t=0 without waiting for relayBatchWindowMs',
    )
  } finally {
    await hub.close()
  }
})

test('superseded pending relay_deadline never emits a stale zombie card after user follow-up', async () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const silentSession = new RelaySession() // never delivers, so relay_deadline would fire if not superseded
  let run = 0
  const agent = new ScriptedAgent(() => {
    run += 1
    if (run === 1)
      return [{ type: 'report', status: 'waiting', summary: 'Waiting for confirmation.' }]
    return [{ type: 'report', status: 'ready', summary: 'Confirmed and completed.' }]
  })
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: silentSession,
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    timing: { relayWaitMs: 30_000, relayBatchWindowMs: 0 },
    now: () => now,
  })
  try {
    hub.receive(guiInstruct('zombie-1', 'start blocking task'))
    await hub.drain()
    assert.equal(silentSession.relays.length, 1)

    // User replies before the 30s relay_deadline elapses -> supersedes the pending waiting relay.
    now += 5_000
    const replyEv: GuiEvent = {
      source: 'gui',
      kind: 'reply',
      requestId: 'zombie-reply-1',
      login: 'alice',
      thread: 'gui:zombie-1',
      text: '确认',
    }
    hub.receive(replyEv)
    await hub.drain()

    // Advance past the original 30s deadline -> only the latest ready fallback may appear, never the superseded waiting card.
    now += 60_000
    await hub.drain()

    const db = new DatabaseSync(dbPath, { readOnly: true })
    try {
      const mainItems = readConversationPage(db, { to: 'main' }).items
      const waitingCards = mainItems.filter((i) =>
        i.taskCard?.summary.includes('Waiting for confirmation'),
      )
      assert.equal(
        waitingCards.length,
        0,
        'superseded waiting relay_deadline must not emit a zombie card after user replied',
      )
      const readyCards = mainItems.filter((i) =>
        i.taskCard?.summary.includes('Confirmed and completed'),
      )
      assert.equal(readyCards.length, 1, 'latest ready report must still deliver cleanly')
    } finally {
      db.close()
    }
  } finally {
    await hub.close()
  }
})

test('Phase 1 (interrupt-free): non-urgent relays defer while Router is busy, coalesce on idle, and urgent relays bypass deferral', async () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000
  let busy = false
  const idleListeners = new Set<() => void>()
  const singles: RelayCard[] = []
  const batches: RelayCard[][] = []
  let engine!: SessionEngine

  const busyAwareSession: MainSession = {
    bind(e) {
      engine = e
    },
    isBusy() {
      return busy
    },
    onIdle(fn) {
      idleListeners.add(fn)
      return () => idleListeners.delete(fn)
    },
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    async relay(card) {
      singles.push(card)
      engine.deliver(card.reportId, `Single: ${card.ticketId}`)
    },
    async relayBatch(cards) {
      batches.push(cards)
      engine.deliverBatch!({
        summary: `Batch of ${cards.length}`,
        items: cards.map((c) => ({ reportId: c.reportId, summary: `Done ${c.ticketId}` })),
      })
    },
  }

  const agent = new ScriptedAgent((ctx) => {
    const raw = ctx.contextFile ? readFileSync(ctx.contextFile, 'utf8') : ''
    if (raw.includes('urgent-blocked'))
      return [{ type: 'report', status: 'blocked', summary: 'Blocked now!' }]
    return [{ type: 'report', status: 'ready', summary: 'Completed cleanly.' }]
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: busyAwareSession,
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    timing: { relayWaitMs: 10_000, relayBatchWindowMs: 0, relayMaxDeferMs: 5_000 },
    now: () => now,
  })
  try {
    // Route two non-urgent tasks while Router stays busy (simulating an active multi-turn route in flight).
    busy = true
    hub.receive(guiInstruct('busy-1', 'normal task A'))
    hub.receive(guiInstruct('busy-2', 'normal task B'))
    await hub.drain()
    assert.equal(singles.length, 0, 'non-urgent relays must defer while Router is busy')
    assert.equal(batches.length, 0)

    // Urgent blocked report arrives while Router is busy -> must NOT defer.
    hub.receive(guiInstruct('busy-urgent', 'urgent-blocked task'))
    await hub.drain()
    assert.equal(singles.length, 1, 'urgent blocked relay must bypass busy deferral')
    assert.equal(singles[0].status, 'blocked')
    assert.equal(batches.length, 0, 'deferred non-urgent relays remain waiting until idle')

    // Router goes idle -> deferred relays flush immediately in one batch without advancing clock!
    busy = false
    for (const fn of [...idleListeners]) fn()
    await hub.drain()
    assert.equal(
      batches.length,
      1,
      'deferred non-urgent relays coalesce into one relayBatch on idle',
    )
    assert.equal(batches[0].length, 2)
  } finally {
    await hub.close()
  }
})

test('Phase 1 (interrupt-free): relay deferral caps at relayMaxDeferMs without firing premature relay_deadline', async () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  const singles: RelayCard[] = []
  let engine!: SessionEngine

  const alwaysBusySession: MainSession = {
    bind(e) {
      engine = e
    },
    isBusy: () => true,
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    async relay(card) {
      singles.push(card)
      engine.deliver(card.reportId, 'Delivered after max defer cap.')
    },
  }

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: alwaysBusySession,
    executor: new Runner({
      agent: new ScriptedAgent(ready('Done under busy.')),
      workRoot: tempDbPath() + '.work',
    }),
    timing: { relayWaitMs: 2_000, relayBatchWindowMs: 0, relayMaxDeferMs: 3_000 },
    now: () => now,
  })
  try {
    hub.receive(guiInstruct('cap-1', 'run under busy router'))
    await hub.drain()
    assert.equal(singles.length, 0, 'deferred at t=0')

    // Advance 1s at a time: still deferred at +1s and +2s, and relay_deadline must NOT prematurely deliver!
    now += 1_000
    await hub.drain()
    now += 1_000
    await hub.drain()
    assert.equal(singles.length, 0, 'still deferred at +2s (< 3s cap)')
    const dbMid = new DatabaseSync(dbPath, { readOnly: true })
    assert.equal(
      readConversationPage(dbMid, { to: 'main' }).items.filter((i) => i.taskCard).length,
      0,
      'relay_deadline must be extended along with deferral so fallback does not beat relay',
    )
    dbMid.close()

    // At +3s (== relayMaxDeferMs), deferral cap expires and relay fires even though isBusy() is still true.
    now += 1_000
    await hub.drain()
    assert.equal(singles.length, 1, 'relay must flush once relayMaxDeferMs elapses')
  } finally {
    await hub.close()
  }
})

test('Phase 1 (moot-dropping): drops stale/archived/superseded/batch-duplicate relays without invoking Router, while keeping auto-ended ready relays', async () => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  let busy = false
  const relayed: RelayCard[] = []
  const batches: RelayCard[][] = []
  let engine!: SessionEngine

  const session: MainSession = {
    bind(e) {
      engine = e
    },
    isBusy: () => busy,
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    async relay(card) {
      relayed.push(card)
      engine.deliver(card.reportId, `Relayed ${card.ticketId}`)
    },
    async relayBatch(cards) {
      batches.push(cards)
      engine.deliverBatch!({
        summary: 'Batch',
        items: cards.map((c) => ({ reportId: c.reportId, summary: c.ticketId })),
      })
    },
  }

  let run = 0
  const agent = new ScriptedAgent(() => {
    run += 1
    if (run === 1) return [{ type: 'report', status: 'ready', summary: 'Normal ready ticket' }]
    if (run === 2) return [{ type: 'report', status: 'ready', summary: 'Archived before relay' }]
    return [{ type: 'report', status: 'waiting', summary: 'Needs answer before close' }]
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    timing: { relayWaitMs: 60_000, relayBatchWindowMs: 0, relayMaxDeferMs: 5_000 },
    now: () => now,
  })
  try {
    // 1. Normal auto-ended ready ticket must NOT be treated as moot.
    hub.receive(guiInstruct('moot-normal', 'normal ready'))
    await hub.drain()
    assert.equal(relayed.length, 1, 'auto-ended ready ticket must relay normally')

    // 2. Defer ready ticket while busy, then archive it before relay runs -> dropped as ticket_archived.
    busy = true
    hub.receive(guiInstruct('moot-arch', 'to archive'))
    await hub.drain()
    assert.equal(relayed.length, 1, 'deferred while busy')
    const archTicket = hub.tickets().find((t) => t.title?.includes('to archive'))!
    assert.equal(archTicket.ended?.reason, 'ready')
    assert.equal(
      hub.archiveTicket(archTicket.id, { login: 'alice', admin: true }, 'done'),
      'archived',
    )
    busy = false
    now += 2_000
    await hub.drain()
    assert.equal(relayed.length, 1, 'archived ticket relay must be dropped without waking Router')

    // 3. Direct unit check for isRelayMoot + runRelayBatch deduplication (same ticketId, newer report wins).
    const db = new DatabaseSync(dbPath)
    busy = true
    hub.receive(guiInstruct('moot-wait', 'waiting then superseded'))
    await hub.drain()
    const waitTicket = hub.tickets().find((t) => t.title?.includes('waiting then superseded'))!
    const waitAssign = db
      .prepare('SELECT id FROM assignment WHERE ticket_id = ? LIMIT 1')
      .get(waitTicket.id) as { id: string }
    const olderRep = db
      .prepare('SELECT id FROM report WHERE ticket_id = ? ORDER BY id DESC LIMIT 1')
      .get(waitTicket.id) as { id: number }
    // Ensure olderRep is undelivered (urgent waiting was relayed above, so delete its delivered mark to simulate an in-flight older report)
    db.prepare('DELETE FROM hub_state WHERE key = ?').run(`report_delivered:${olderRep.id}`)
    const newerId = Number(
      db
        .prepare(
          "INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, 'ready', ?, ?)",
        )
        .run(
          waitTicket.id,
          waitAssign.id,
          JSON.stringify({ status: 'ready', summary: 'Newer' }),
          now,
        ).lastInsertRowid,
    )
    assert.equal(
      isRelayMoot(
        { db },
        { reportId: olderRep.id, ticketId: waitTicket.id },
        {
          speaker: 'router',
          author: 'router',
          status: 'waiting',
          event: 'waiting',
          needsPerson: true,
          rawText: 'wait',
          emitMainCard: true,
        },
      ),
      'superseded_by_newer_report',
    )
    // Calling runRelayBatch with two relays for the same ticket drops the older one and relays only the newer one once.
    const ctxStub = { db, now: () => now, mainSession: session } as never
    const countBefore = relayed.length
    await runRelayBatch(ctxStub, [
      { reportId: olderRep.id, ticketId: waitTicket.id },
      { reportId: newerId, ticketId: waitTicket.id },
    ])
    assert.equal(relayed.length, countBefore + 1, 'only the latest report in the batch is relayed')
    assert.equal(relayed.at(-1)!.reportId, newerId)
    const mootLogs = db
      .prepare("SELECT data FROM journal WHERE kind = 'report.relay_dropped_moot'")
      .all() as { data: string }[]
    assert.ok(mootLogs.some((r) => JSON.parse(r.data).reason === 'ticket_archived'))
    assert.ok(mootLogs.some((r) => JSON.parse(r.data).reason === 'superseded_in_batch'))
    // Also verify runRelay handles missing report gracefully.
    await runRelay(ctxStub, { reportId: 999999, ticketId: waitTicket.id })
    db.close()
  } finally {
    await hub.close()
  }
})

test('Phase 1 (PiMainSession): tracks isBusy/onIdle around route() and queues relay as followUp without interrupting', async (t) => {
  let reqCount = 0
  let releaseRouteResponse!: () => void
  const routeGate = new Promise<void>((r) => {
    releaseRouteResponse = r
  })
  let routeInFlightSeen = false

  const srv = createServer(async (_req, res) => {
    reqCount += 1
    res.writeHead(200, { 'content-type': 'text/event-stream' })
    const writeChunk = (delta: Record<string, unknown>, finish: string | null = null) => {
      res.write(
        `data: ${JSON.stringify({
          id: `c-${reqCount}`,
          object: 'chat.completion.chunk',
          created: 1,
          model: 'm1',
          choices: [{ index: 0, delta, finish_reason: finish }],
        })}\n\n`,
      )
    }
    if (reqCount === 1) {
      routeInFlightSeen = true
      await routeGate
      writeChunk({
        role: 'assistant',
        tool_calls: [
          {
            index: 0,
            id: 'call_1',
            type: 'function',
            function: {
              name: 'route',
              arguments: JSON.stringify({
                decisions: [{ triggerId: 'github:comment:7001', decision: 'ignore', note: 'ok' }],
              }),
            },
          },
        ],
      })
      writeChunk({}, 'tool_calls')
    } else if (reqCount === 2) {
      writeChunk({ role: 'assistant', content: 'Ignored.' })
      writeChunk({}, 'stop')
    } else if (reqCount === 3) {
      writeChunk({
        role: 'assistant',
        tool_calls: [
          {
            index: 0,
            id: 'call_2',
            type: 'function',
            function: {
              name: 'deliver',
              arguments: JSON.stringify({ reportId: 1, text: 'Relayed cleanly after turn.' }),
            },
          },
        ],
      })
      writeChunk({}, 'tool_calls')
    } else {
      writeChunk({ role: 'assistant', content: 'Delivered.' })
      writeChunk({}, 'stop')
    }
    res.end('data: [DONE]\n\n')
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))

  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/v1`
  const models = createModels()
  models.setProvider(
    createProvider({
      id: 'stub',
      name: 'stub',
      baseUrl,
      auth: { apiKey: { name: 'stub', resolve: async () => ({ auth: { apiKey: 'k' } }) } },
      models: [
        {
          id: 'm1',
          name: 'm1',
          api: 'openai-completions',
          provider: 'stub',
          baseUrl,
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 128000,
          maxTokens: 4096,
        } as never,
      ],
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )

  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-followup-'))
  const session = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
  })
  const deliveredCalls: { reportId: number; text: string }[] = []
  const decided = new Map<string, { decision: 'ignore' }>()
  session.bind({
    route(ds) {
      for (const d of ds) decided.set(d.triggerId, { decision: 'ignore' })
      return { applied: ds.map((d) => d.triggerId), deduped: [], rejected: [] }
    },
    evalContext: () => ({ error: 'unused' }),
    reportContext: () => ({ error: 'unused' }),
    deliver(reportId, text) {
      deliveredCalls.push({ reportId, text })
      return { delivered: true }
    },
    reply: () => ({ id: 'r1', deduped: false }),
    decisionFor: (id) => decided.get(id),
  })
  await session.open()
  t.after(() => session.close())

  let idleFired = 0
  const unsub = session.onIdle(() => {
    idleFired += 1
  })
  assert.equal(session.isBusy(), false)

  const routePromise = session.route([
    {
      triggerId: 'github:comment:7001',
      threadId: 'github:acme/app#1',
      strength: 'explicit',
      actor: 'alice',
      text: 'hi',
      meta: {},
    },
  ])
  while (!routeInFlightSeen) await new Promise((r) => setTimeout(r, 5))
  assert.equal(session.isBusy(), true)

  // Queue a relay while route() is mid-flight -> must queue as followUp and NOT abort/steer the active route() turn.
  await session.relay({
    kind: 'relay',
    reportId: 1,
    ticketId: 'T-1',
    status: 'ready',
    role: 'work',
  })
  releaseRouteResponse()
  const routes = await routePromise
  assert.equal(routes[0].decision, 'ignore')
  assert.equal(session.isBusy(), false)
  assert.equal(idleFired, 1)
  unsub()

  for (let i = 0; i < 60 && deliveredCalls.length === 0; i++)
    await new Promise((r) => setTimeout(r, 10))
  assert.deepEqual(deliveredCalls, [{ reportId: 1, text: 'Relayed cleanly after turn.' }])
})
