// E9: Ticket dependency DAG, backlog scheduling, cycle detection, and restart recovery.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openHub } from '../../src/hub/hub.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { defaultClientSources, ScriptedAgent, tempDbPath } from '../support/fakes.ts'

class AcceptMainSession implements MainSession {
  async route(candidates: Candidate[]): Promise<Route[]> {
    return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
  }
}

const guiInstruct = (e: Omit<GuiEvent, 'source' | 'kind'>): GuiEvent => ({
  source: 'gui',
  kind: 'instruct',
  ...e,
})

test('E9 DAG: chain unlock (A -> B -> C), multi-predecessor join (A, B -> C), cycle rejection, and backlog start', async (t) => {
  const dbPath = tempDbPath()
  const startedPrompts: string[] = []
  const releaseGate: Record<string, () => void> = {}
  const agent = new ScriptedAgent((ctx) => {
    startedPrompts.push(ctx.prompt)
    return [
      { type: 'usage', inputTokens: 1200, outputTokens: 300, costUsd: 0.02 },
      { type: 'report', status: 'ready', summary: `Done: ${ctx.ticketId}` },
      { type: 'turn_end' },
    ]
  })
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptMainSession(),
    executor: new Runner({ agent, workRoot: dbPath + '.work' }),
  })
  t.after(() => hub.close())

  // 1) Create ticket A in backlog so it stays open and does not auto-run yet.
  hub.receive(
    guiInstruct({ requestId: 'req-a', login: 'alice', text: 'Task A', startMode: 'backlog' }),
  )
  await hub.drain()
  const ticketA = hub.tickets().find((x) => x.title === 'Task A')
  assert.ok(ticketA)
  assert.equal(ticketA.phase, 'idle')
  assert.equal(ticketA.statusReason, 'backlog')
  assert.equal(agent.starts.length, 0)

  // 2) Create ticket B depending on A (immediate mode -> waits on A).
  hub.receive(
    guiInstruct({
      requestId: 'req-b',
      login: 'alice',
      text: 'Task B',
      dependsOn: [ticketA.id],
    }),
  )
  await hub.drain()
  const ticketB = hub.tickets().find((x) => x.title === 'Task B')
  assert.ok(ticketB)
  assert.equal(ticketB.phase, 'idle')
  assert.equal(ticketB.statusReason, 'waiting_deps')
  assert.deepEqual(ticketB.dependsOn, [ticketA.id])
  assert.deepEqual(hub.ticket(ticketA.id)?.blocks, [ticketB.id])
  assert.equal(agent.starts.length, 0)

  // 3) Create ticket C depending on BOTH A and B (multi-predecessor join).
  hub.receive(
    guiInstruct({
      requestId: 'req-c',
      login: 'alice',
      text: 'Task C',
      dependsOn: [ticketA.id, ticketB.id],
    }),
  )
  await hub.drain()
  const ticketC = hub.tickets().find((x) => x.title === 'Task C')
  assert.ok(ticketC)
  assert.equal(ticketC.phase, 'idle')
  assert.equal(ticketC.statusReason, 'waiting_deps')
  assert.deepEqual(ticketC.dependsOn, [ticketA.id, ticketB.id].sort())

  // 4) Cycle detection: trying to make A depend on C must fail with 400.
  const cyc = hub.setTicketDeps(ticketA.id, [ticketC.id], { login: 'alice', admin: true })
  assert.equal(cyc.ok, false)
  if (!cyc.ok) {
    assert.equal(cyc.status, 400)
    assert.match(cyc.error, /circular/i)
  }

  // 5) Starting A from backlog runs A -> A ends -> unlocks B -> B ends -> unlocks C -> C ends!
  const started = hub.startTicket(ticketA.id, { login: 'alice', admin: true })
  assert.equal(started.ok, true)
  if (started.ok) assert.equal(started.started, true)
  await hub.drain()

  assert.equal(hub.ticket(ticketA.id)?.phase, 'ended')
  assert.equal(hub.ticket(ticketB.id)?.phase, 'ended')
  assert.equal(hub.ticket(ticketC.id)?.phase, 'ended')
  assert.equal(agent.starts.length, 3)
  assert.deepEqual(
    agent.starts.map((s) => s.ticketId),
    [ticketA.id, ticketB.id, ticketC.id],
  )
  // Usage summary is populated on TicketView.
  assert.deepEqual(hub.ticket(ticketA.id)?.usageSummary, { totalTokens: 1500, costUsd: 0.02 })
  assert.ok(releaseGate)
})

test('E9 DAG: multi-predecessor join waits until ALL predecessors finish and survives Hub restart', async (t) => {
  const dbPath = tempDbPath()
  const makeHub = (agent: ScriptedAgent) =>
    openHub({
      clientSources: defaultClientSources(),
      dbPath,
      allowlist: ['alice'],
      sources: [],
      mainSession: new AcceptMainSession(),
      executor: new Runner({ agent, workRoot: dbPath + '.work' }),
    })

  const agent1 = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])
  const hub1 = makeHub(agent1)

  hub1.receive(
    guiInstruct({ requestId: 'j-a', login: 'alice', text: 'Pre A', startMode: 'backlog' }),
  )
  hub1.receive(
    guiInstruct({ requestId: 'j-b', login: 'alice', text: 'Pre B', startMode: 'backlog' }),
  )
  await hub1.drain()
  const tA = hub1.tickets().find((x) => x.title === 'Pre A')!
  const tB = hub1.tickets().find((x) => x.title === 'Pre B')!

  hub1.receive(
    guiInstruct({
      requestId: 'j-c',
      login: 'alice',
      text: 'Join C',
      dependsOn: [tA.id, tB.id],
    }),
  )
  await hub1.drain()
  const tC = hub1.tickets().find((x) => x.title === 'Join C')!
  assert.equal(hub1.ticket(tC.id)?.statusReason, 'waiting_deps')

  // Finish only A -> C must remain waiting_deps.
  hub1.startTicket(tA.id, { login: 'alice', admin: true })
  await hub1.drain()
  assert.equal(hub1.ticket(tA.id)?.phase, 'ended')
  assert.equal(hub1.ticket(tC.id)?.phase, 'idle')
  assert.equal(hub1.ticket(tC.id)?.statusReason, 'waiting_deps')
  assert.equal(agent1.starts.length, 1)

  // Close and reopen Hub on the same SQLite database.
  await hub1.close()

  const agent2 = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'done after restart' },
    { type: 'turn_end' },
  ])
  const hub2 = makeHub(agent2)
  t.after(() => hub2.close())

  assert.equal(hub2.ticket(tB.id)?.statusReason, 'backlog')
  assert.equal(hub2.ticket(tC.id)?.statusReason, 'waiting_deps')

  // Starting B after restart finishes B and automatically unlocks and runs C!
  hub2.startTicket(tB.id, { login: 'alice', admin: true })
  await hub2.drain()
  assert.equal(hub2.ticket(tB.id)?.phase, 'ended')
  assert.equal(hub2.ticket(tC.id)?.phase, 'ended')
  assert.deepEqual(
    agent2.starts.map((s) => s.ticketId),
    [tB.id, tC.id],
  )
})

test('E9 DAG ownership: non-admin cannot attach another user ticket as dependency via setTicketDeps or trigger eval', async (t) => {
  const dbPath = tempDbPath()
  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: new AcceptMainSession(),
    executor: new Runner({ agent, workRoot: dbPath + '.work' }),
  })
  t.after(() => hub.close())
  hub.users.add('alice', { admin: true })
  hub.users.add('bob')

  // Admin alice creates a private backlog ticket; non-admin bob creates two backlog tickets.
  hub.receive(
    guiInstruct({
      requestId: 'own-alice-1',
      login: 'alice',
      text: 'Alice private task',
      startMode: 'backlog',
    }),
  )
  hub.receive(
    guiInstruct({
      requestId: 'own-bob-1',
      login: 'bob',
      text: 'Bob task 1',
      startMode: 'backlog',
    }),
  )
  hub.receive(
    guiInstruct({
      requestId: 'own-bob-2',
      login: 'bob',
      text: 'Bob task 2',
      startMode: 'backlog',
    }),
  )
  await hub.drain()

  const aliceTicket = hub.tickets().find((x) => x.title === 'Alice private task')!
  const bobTicket1 = hub.tickets().find((x) => x.title === 'Bob task 1')!
  const bobTicket2 = hub.tickets().find((x) => x.title === 'Bob task 2')!
  assert.ok(aliceTicket && bobTicket1 && bobTicket2)

  // 1) Non-admin bob referencing alice's ticket via setTicketDeps fails with identical 400 error as nonexistent ticket.
  const crossUser = hub.setTicketDeps(bobTicket1.id, [aliceTicket.id], {
    login: 'bob',
    admin: false,
  })
  const nonexistent = hub.setTicketDeps(bobTicket1.id, ['T-nonexistent-999999'], {
    login: 'bob',
    admin: false,
  })
  assert.deepEqual(crossUser, {
    ok: false,
    status: 400,
    error: `unknown dependency ticket ${aliceTicket.id}`,
  })
  assert.deepEqual(nonexistent, {
    ok: false,
    status: 400,
    error: 'unknown dependency ticket T-nonexistent-999999',
  })

  // 2) Non-admin bob can still depend on his own ticket, and admin alice can depend on bob's ticket.
  const bobOwn = hub.setTicketDeps(bobTicket2.id, [bobTicket1.id], { login: 'bob', admin: false })
  assert.equal(bobOwn.ok, true)
  assert.deepEqual(hub.ticket(bobTicket2.id)?.dependsOn, [bobTicket1.id])

  const adminCross = hub.setTicketDeps(aliceTicket.id, [bobTicket1.id], {
    login: 'alice',
    admin: true,
  })
  assert.equal(adminCross.ok, true)
  assert.deepEqual(hub.ticket(aliceTicket.id)?.dependsOn, [bobTicket1.id])

  // 3) Defense-in-depth in eval.ts: non-admin trigger with cross-user dependsOn drops alice's ticket
  //    while retaining bob's own ticket; admin trigger retains cross-user dependsOn.
  hub.receive(
    guiInstruct({
      requestId: 'own-bob-eval',
      login: 'bob',
      text: 'Bob eval task',
      dependsOn: [aliceTicket.id, bobTicket1.id],
    }),
  )
  hub.receive(
    guiInstruct({
      requestId: 'own-alice-eval',
      login: 'alice',
      text: 'Alice eval task',
      dependsOn: [bobTicket1.id],
    }),
  )
  await hub.drain()

  const bobEval = hub.tickets().find((x) => x.title === 'Bob eval task')!
  const aliceEval = hub.tickets().find((x) => x.title === 'Alice eval task')!
  assert.deepEqual(bobEval.dependsOn, [bobTicket1.id])
  assert.deepEqual(aliceEval.dependsOn, [bobTicket1.id])
})
