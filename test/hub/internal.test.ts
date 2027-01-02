import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { openHub, type HubOptions } from '../../src/hub/hub.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { AgentEvent, AssignmentContext } from '../../src/adapters/runner/agents/adapter.ts'
import {
  defaultClientSources,
  AcceptAllMainSession,
  FakeGitHub,
  ScriptedAgent,
  issueComment,
  tempDbPath,
} from '../support/fakes.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import { DEFAULT_SETTINGS } from '../../src/config/defaults.ts'

const MINUTE = 60_000
const ask = (requestId: string, text = 'upgrade the skills') => ({
  source: 'cli' as const,
  kind: 'ask' as const,
  requestId,
  login: 'me',
  text,
})
const reply = (requestId: string, thread: string, text: string) => ({
  source: 'cli' as const,
  kind: 'reply' as const,
  requestId,
  login: 'me',
  text,
  thread,
})
const rule = (over: object = {}) => ({
  id: 'regression',
  instruction: 'Run the regression suite against the change described in the context file.',
  match: { source: 'internal', topic: 'regression' },
  owner: 'me',
  mode: 'auto' as const,
  ...over,
})

function setup(agent: ScriptedAgent, over: Partial<HubOptions> = {}) {
  const clock = { now: Date.UTC(2026, 10, 9, 9) }
  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['me'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    now: () => clock.now,
    rules: [rule()],
    ...over,
  })
  const sent = () => {
    const db = new DatabaseSync(dbPath, { readOnly: true })
    const rows = db.prepare('SELECT body FROM cli_message ORDER BY id').all() as { body: string }[]
    db.close()
    return rows.map((r) => r.body)
  }
  return { hub, clock, sent }
}

const isRegression = (ctx: AssignmentContext) => /rule regression/.test(ctx.prompt)

test('emit asks for follow-on work: a rule covering its topic starts a new ticket with the request as data', async () => {
  const agent = new ScriptedAgent((ctx): AgentEvent[] =>
    isRegression(ctx)
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'Regression suite green' },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'Upgraded',
            emit: [
              { key: 'verify', topic: 'regression', text: 'Check skills v2 against the suite' },
            ],
          },
        ],
  )
  const { hub } = setup(agent)
  hub.receive(ask('r1'))
  await hub.drain()

  assert.equal(agent.starts.length, 2)
  assert.match(
    agent.starts[1].prompt,
    /for @me, started by rule regression: Run the regression suite/,
  )
  assert.doesNotMatch(agent.starts[1].prompt, /Check skills v2/)
  assert.equal(hub.tickets().length, 2)
  const trigger = `internal:${agent.starts[0].ticketId}:verify`
  assert.equal(hub.why(trigger).outcome, 'accepted')
  assert.match(JSON.stringify(hub.trace(trigger).entries), /"depth":1/)
  await hub.close()
})

test('a chain of emits stops at depth 3: the fourth is recorded, not admitted, and the owner is told once', async () => {
  let n = 0
  const agent = new ScriptedAgent((): AgentEvent[] => [
    { type: 'text', text: 'x' },
    {
      type: 'report',
      status: 'ready',
      summary: `step ${++n}`,
      emit: [{ key: 'next', topic: 'regression', text: 'keep going' }],
    },
  ])
  const { hub, sent } = setup(agent)
  hub.receive(ask('r2'))
  await hub.drain()

  assert.equal(agent.starts.length, 4, 'the asked ticket and three emitted ones')
  const refused = hub.decisions().length
  assert.equal(refused, 4)
  const deep = hub
    .tickets()
    .map((t) => `internal:${t.id}:next`)
    .find((id) => hub.why(id).outcome === 'not_admitted')!
  assert.equal(hub.why(deep).reason, 'depth')
  assert.equal(sent().filter((m) => /chain of agents asking agents/.test(m)).length, 1)
  await hub.close()
})

test('emit with no rule for its topic is not admitted; the same key emitted again is one trigger', async () => {
  const agent = new ScriptedAgent((ctx): AgentEvent[] =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'again',
            emit: [{ key: 'docs', topic: 'docs', text: 'update the docs' }],
          },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'waiting',
            summary: 'which docs?',
            emit: [{ key: 'docs', topic: 'docs', text: 'update the docs' }],
          },
        ],
  )
  const { hub } = setup(agent)
  hub.receive(ask('r3'))
  await hub.drain()
  const ticket = hub.tickets()[0].id
  hub.receive(reply('r3b', 'cli:r3', 'the README'))
  await hub.drain()

  assert.equal(hub.why(`internal:${ticket}:docs`).reason, 'no_rule')
  assert.equal(
    hub.trace(`internal:${ticket}:docs`).entries.filter((e) => e.kind === 'trigger.received')
      .length,
    1,
  )
  await hub.close()
})

test('later wakes the same ticket in its session when it is due; a newer later with the same key replaces it', async () => {
  const agent = new ScriptedAgent((ctx): AgentEvent[] => {
    if (/reminder/.test(ctx.prompt))
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'ready', summary: 'CI is green; done' },
      ]
    return [
      { type: 'text', text: 'x' },
      {
        type: 'report',
        status: 'waiting',
        summary: 'waiting for CI',
        later: { key: 'ci', after_seconds: 600, about: 'check CI' },
      },
    ]
  })
  const { hub, clock } = setup(agent)
  hub.receive(ask('r4'))
  await hub.drain()
  const ticket = hub.tickets()[0].id
  // Asked again in the meantime: the agent sets the same reminder anew, from now.
  clock.now += 5 * MINUTE
  hub.receive(reply('r4b', 'cli:r4', 'any news?'))
  await hub.drain()
  assert.equal(agent.starts.length, 2)

  clock.now += 6 * MINUTE
  await hub.drain()
  assert.equal(agent.starts.length, 2, 'the first reminder was replaced')
  clock.now += 5 * MINUTE
  await hub.drain()

  assert.equal(agent.starts.length, 3)
  assert.equal(agent.starts[2].resumeRef, agent.starts[0].resumeRef ?? 'sess-1')
  assert.equal(hub.tickets().find((t) => t.id === ticket)!.phase, 'ended')
  assert.equal(hub.decisions().length, 1, 'a reminder is no new work: no Eval')
  await hub.close()
})

test('a long-lived ticket that keeps asking for its own kind of work still stops at depth 3', async () => {
  let n = 0
  const agent = new ScriptedAgent((): AgentEvent[] => [
    { type: 'text', text: 'x' },
    {
      type: 'report',
      status: 'ready',
      summary: `run ${++n}`,
      emit: [{ key: `k${n}`, topic: 'regression', text: 'again' }],
    },
  ])
  const { hub } = setup(agent, { rules: [rule({ ticket: 'long_lived' })] })
  hub.receive(ask('r5'))
  await hub.drain()

  // The asked ticket (depth 0) emits depth 1, which opens the long-lived ticket; its runs emit 2, 3, then 4 is refused.
  assert.equal(agent.starts.length, 4)
  assert.equal(hub.tickets().length, 2)
  await hub.close()
})

test('two requests for a long-lived rule at once still make one ticket', async () => {
  const agent = new ScriptedAgent((ctx): AgentEvent[] =>
    isRegression(ctx) || ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'checked' },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'two asks',
            emit: [
              { key: 'a', topic: 'regression', text: 'one' },
              { key: 'b', topic: 'regression', text: 'two' },
            ],
          },
        ],
  )
  const { hub } = setup(agent, { rules: [rule({ ticket: 'long_lived' })] })
  hub.receive(ask('r6'))
  await hub.drain()

  assert.equal(hub.tickets().length, 2, 'the asked ticket and one long-lived ticket')
  await hub.close()
})

test('emitted work runs for the person behind the chain, at no lower a data class than its origin', async () => {
  const agent = new ScriptedAgent((ctx): AgentEvent[] =>
    isRegression(ctx)
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'ok' },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'done',
            emit: [{ key: 'v', topic: 'regression', text: 'verify' }],
          },
        ],
  )
  const settings = {
    defaultClass: 'coder.high',
    placement: {
      classes: { 'coder.high': { needs: [] } },
      dataClasses: {
        levels: ['personal', 'company'],
        providers: { personal: ['any'], company: ['any'] },
      },
    },
    sources: { cli: { default: 'company' } },
  }
  const { hub } = setup(agent, { settings, rules: [rule({ owner: 'boss' })] })
  hub.receive(ask('r7'))
  await hub.drain()

  const emitted = hub
    .trace(`internal:${agent.starts[0].ticketId}:v`)
    .entries.find((e) => e.kind === 'ticket.created')!
  assert.deepEqual([emitted.data.initiator, emitted.data.dataClass], ['me', 'company'])
  await hub.close()
})

test('a reminder for a ticket that has ended is dropped, never evaluated as new work', async () => {
  const agent = new ScriptedAgent((): AgentEvent[] => [
    { type: 'text', text: 'x' },
    {
      type: 'report',
      status: 'ready',
      summary: 'done',
      later: { key: 'ci', after_seconds: 60, about: 'check CI' },
    },
  ])
  const { hub, clock } = setup(agent, { rules: [rule({ match: { source: 'internal' } })] })
  hub.receive(ask('r8'))
  await hub.drain()
  hub.closeTicket(hub.tickets()[0].id, { login: 'me', admin: true })
  clock.now += 2 * MINUTE
  await hub.drain()

  assert.equal(hub.tickets().length, 1)
  assert.equal(agent.starts.length, 1)
  await hub.close()
})

test('a reminder does not reset the chain: work woken by later emits at its own depth, so chains still stop at 3', async () => {
  let n = 0
  const agent = new ScriptedAgent((ctx): AgentEvent[] =>
    /reminder/.test(ctx.prompt)
      ? [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: `woke ${++n}`,
            emit: [{ key: `k${n}`, topic: 'regression', text: 'again' }],
          },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'waiting',
            summary: `wait ${++n}`,
            later: { key: 'ci', after_seconds: 60, about: 'check CI' },
          },
        ],
  )
  const { hub, clock } = setup(agent)
  hub.receive(ask('r9'))
  await hub.drain()
  for (let i = 0; i < 4; i++) {
    clock.now += 2 * MINUTE
    await hub.drain()
  }

  // How far each ticket really is from the asked one, following the tickets that asked for it.
  const parent = new Map(
    hub.tickets().map((t) => {
      const opened = hub.trace(t.id).entries.find((e) => e.kind === 'ticket.created')!.triggerId!
      return [
        t.id,
        hub.trace(opened).entries.find((e) => e.kind === 'trigger.received')!.data.origin as
          | string
          | undefined,
      ]
    }),
  )
  const distance = (id: string): number => (parent.get(id) ? 1 + distance(parent.get(id)!) : 0)
  const distances = hub.tickets().map((t) => distance(t.id))
  assert.ok(Math.max(...distances) >= 3)
  assert.ok(Math.max(...distances) <= 3, `distances from the asked ticket: ${distances.join(',')}`)
  await hub.close()
})

test('emitted work into a long-lived rule gets a ticket per person behind it', async () => {
  const agent = new ScriptedAgent((ctx): AgentEvent[] =>
    /rule regression/.test(ctx.prompt) || ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'checked' },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'done',
            emit: [{ key: 'v', topic: 'regression', text: 'verify' }],
          },
        ],
  )
  const { hub } = setup(agent, {
    allowlist: ['me', 'bob'],
    rules: [rule({ ticket: 'long_lived', owner: 'boss' })],
  })
  hub.receive(ask('r10'))
  await hub.drain()
  hub.receive({
    source: 'cli',
    kind: 'ask',
    requestId: 'r11',
    login: 'bob',
    text: 'upgrade the skills',
  } as never)
  await hub.drain()

  const owners = hub
    .tickets()
    .map((t) => hub.trace(t.id).entries.find((e) => e.kind === 'ticket.created')!.data.initiator)
    .sort()
  assert.deepEqual(owners, ['bob', 'bob', 'me', 'me'])
  const longLived = agent.starts.filter((s) => /rule regression/.test(s.prompt))
  assert.match(
    longLived.map((s) => s.prompt).join('\n'),
    /for @me[\s\S]*for @bob|for @bob[\s\S]*for @me/,
  )
  await hub.close()
})

test('work from a pinned ticket pins the long-lived ticket it joins', async () => {
  const github = new FakeGitHub()
  const agent = new ScriptedAgent((ctx): AgentEvent[] =>
    /rule regression/.test(ctx.prompt) || ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'checked' },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'done',
            emit: [{ key: 'v', topic: 'regression', text: 'verify' }],
          },
        ],
  )
  const settings = { ...DEFAULT_SETTINGS, sources: { github: { pinned: ['acme/*'] } } }
  const { hub } = setup(agent, {
    settings,
    allowlist: ['alice', 'me'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    rules: [rule({ ticket: 'long_lived', owner: 'alice' })],
  })
  // alice's CLI ticket (portable) opens her long-lived ticket; then her pinned GitHub ticket joins it.
  hub.receive({
    source: 'cli',
    kind: 'ask',
    requestId: 'r12',
    login: 'alice',
    text: 'upgrade the skills',
  } as never)
  await hub.drain()
  const pinnedBefore = hub
    .tickets()
    .flatMap((t) => hub.trace(t.id).entries)
    .filter((e) => e.kind === 'ticket.pinned').length
  hub.receive(issueComment({ body: '@superagent please fix this', user: 'alice' }))
  await hub.drain()

  const pinned = hub
    .tickets()
    .flatMap((t) => hub.trace(t.id).entries)
    .filter((e) => e.kind === 'ticket.pinned')
  assert.equal(pinnedBefore, 0)
  assert.equal(pinned.length, 1)
  assert.equal(hub.tickets().length, 3, 'two asked tickets and one long-lived ticket for alice')
  await hub.close()
})

test('a retried run keeps the depth of the run that failed', async () => {
  let failedOnce = false
  const agent = new ScriptedAgent((ctx): AgentEvent[] => {
    if (!/rule regression/.test(ctx.prompt))
      return [
        { type: 'text', text: 'x' },
        {
          type: 'report',
          status: 'ready',
          summary: 'go',
          emit: [{ key: 'k', topic: 'regression', text: 'next' }],
        },
      ]
    return [
      { type: 'text', text: 'x' },
      {
        type: 'report',
        status: 'ready',
        summary: 'relay',
        emit: [{ key: 'k', topic: 'regression', text: 'next' }],
      },
    ]
  })
  const scripted = agent.events.bind(agent)
  agent.events = async function* (h) {
    // Fail the first run at depth 3 (the fourth start), once.
    if (agent.starts.length === 4 && !failedOnce) {
      failedOnce = true
      yield { type: 'error', message: 'boom' }
      return
    }
    for await (const e of scripted(h)) yield e
  }
  const { hub, clock } = setup(agent, { timing: { retryBaseMs: 1000, retryMaxMs: 1000 } })
  hub.receive(ask('r13'))
  await hub.drain()
  clock.now += 2000
  await hub.drain()

  // Asked (0), then depths 1, 2, 3 — the depth-3 run failed and was retried; its emit (4) is refused.
  assert.ok(failedOnce)
  assert.equal(hub.tickets().length, 4)
  assert.equal(
    hub.tickets().filter((t) => hub.why(`internal:${t.id}:k`).reason === 'depth').length,
    1,
  )
  await hub.close()
})
