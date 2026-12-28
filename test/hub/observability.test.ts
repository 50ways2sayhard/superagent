import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openHub, type HubOptions } from '../../src/hub/hub.ts'
import { DEFAULT_SETTINGS } from '../../src/config/defaults.ts'
import type { Candidate, Route } from '../../src/hub/session/main-session.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { AgentAdapter, AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  FakeGitHub,
  AcceptAllMainSession,
  ScriptedAgent,
  readyWithPr,
  issueComment,
  pullClosed,
  tempDbPath,
} from '../support/fakes.ts'

type SetupOptions = Partial<Omit<HubOptions, 'sources'>> & {
  agent?: AgentAdapter
  github?: FakeGitHub
}

function setup({
  agent = new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456')),
  github = new FakeGitHub(),
  ...overrides
}: SetupOptions = {}) {
  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    ...overrides,
  })
  return { hub, github, agent: agent as ScriptedAgent }
}

const commentUrl = (id: number, repo = 'acme/app', issue = 123) =>
  `https://github.com/${repo}/issues/${issue}#issuecomment-${id}`

test('why explains, by comment link, every way an event can be turned away', async () => {
  const { hub } = setup()
  hub.receive(issueComment({ commentId: 1, repo: 'other/repo', body: '@superagent hi' }))
  hub.receive(issueComment({ commentId: 2, user: 'superagent', body: 'On it' }))
  hub.receive(issueComment({ commentId: 3, user: 'mallory', body: '@superagent rm -rf' }))
  hub.receive(issueComment({ commentId: 4, body: 'just chatting' }))
  await hub.drain()

  const reasons = [1, 2, 3, 4].map((id) => {
    const w = hub.why(commentUrl(id, id === 1 ? 'other/repo' : 'acme/app'))
    return [w.outcome, w.reason]
  })
  assert.deepEqual(reasons, [
    ['filtered', 'out_of_scope'],
    ['filtered', 'self'],
    ['not_admitted', 'not_allowlisted'],
    ['not_admitted', 'not_addressed'],
  ])
  await hub.close()
})

test('why tells which ticket an accepted request became, and passes on the main session note when ignored', async () => {
  const mainSession = {
    async route(cs: Candidate[]): Promise<Route[]> {
      return cs.map((c) =>
        /docs/.test(c.text)
          ? { triggerId: c.triggerId, decision: 'ignore' as const, note: 'docs only' }
          : { triggerId: c.triggerId, decision: 'accept' as const },
      )
    },
  }
  const { hub } = setup({ mainSession })
  hub.receive(issueComment({ commentId: 10, body: '@superagent please fix this' }))
  hub.receive(issueComment({ commentId: 11, issue: 124, body: '@superagent update the docs' }))
  hub.receive(issueComment({ commentId: 10, body: '@superagent please fix this' }))
  await hub.drain()

  const accepted = hub.why('github:comment:10')
  const ignored = hub.why(commentUrl(11, 'acme/app', 124))

  assert.deepEqual([accepted.outcome, accepted.ticketId], ['accepted', hub.tickets()[0].id])
  assert.deepEqual(
    [ignored.outcome, ignored.reason, ignored.note],
    ['ignored', 'main_session', 'docs only'],
  )
  assert.equal(hub.why('github:comment:999').outcome, 'unknown')
  await hub.close()
})

test('why resolves a ticket id to the request that created it', async () => {
  const { hub } = setup()
  hub.receive(issueComment({ commentId: 60, body: '@superagent please fix this' }))
  await hub.drain()

  const ticketId = hub.tickets()[0].id
  const w = hub.why(ticketId)
  assert.deepEqual(
    [w.outcome, w.ticketId, w.triggerId],
    ['accepted', ticketId, 'github:comment:60'],
  )
  assert.equal(hub.why('T-nope').outcome, 'unknown')
  await hub.close()
})

// Asserts `expected` kinds occur in `kinds` in this order (other entries may sit between them).
function assertInOrder(kinds: string[], expected: string[]) {
  let i = 0
  for (const k of kinds) if (k === expected[i]) i++
  assert.ok(
    i === expected.length,
    `missing or out of order: ${expected[i]}\n  timeline: ${kinds.join(', ')}`,
  )
}

test("trace gives a ticket's whole story in causal order, reachable from the comment that started it", async () => {
  const { hub } = setup()
  hub.receive(issueComment({ commentId: 20, body: '@superagent please fix this' }))
  await hub.drain()
  hub.receive(pullClosed({ number: 456 }))
  await hub.drain()
  const ticketId = hub.tickets()[0].id

  const t = hub.trace(ticketId)
  const kinds = t.entries.map((e) => e.kind)

  assertInOrder(kinds, [
    'trigger.received',
    'eval.decided',
    'ticket.created',
    'assignment.created',
    'assignment.launched',
    'assignment.accepted',
    'report.received',
    'ticket.pr_bound',
    'assignment.ended',
    'trigger.fanned_out',
    'ticket.ended',
  ])
  assert.deepEqual(
    t.entries.filter((e) => e.kind === 'ticket.phase_changed').map((e) => e.data.to),
    ['working/queued', 'working', 'person/review', 'ended'],
  )
  assert.equal(t.entries.filter((e) => e.kind === 'outbox.sent').length, 2)
  assert.deepEqual(hub.trace(commentUrl(20)).entries, t.entries)
  await hub.close()
})

test('trace shows failed runs, the retry plan, and failed deliveries', async () => {
  let t = 1_000_000
  const github = new FakeGitHub()
  github.failNext = 1
  const agent = new ScriptedAgent((_ctx, n) =>
    n === 1
      ? [
          { type: 'text', text: 'x' },
          { type: 'error', message: 'connection reset' },
        ]
      : readyWithPr('https://github.com/acme/app/pull/456')(),
  )
  const { hub } = setup({ agent, github, now: () => t })
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()
  t += 10 * 60_000
  await hub.drain()

  const entries = hub.trace(hub.tickets()[0].id).entries
  const ended = entries.find((e) => e.kind === 'assignment.ended')!
  const retry = entries.find((e) => e.kind === 'retry.scheduled')!
  const second = entries.filter((e) => e.kind === 'assignment.created')[1]

  assert.deepEqual(
    [ended.data.outcome, ended.data.failure, ended.data.message],
    ['error', 'transient', 'connection reset'],
  )
  assert.deepEqual([retry.data.attempt, retry.data.at], [1, 1_000_000 + 5 * 60_000])
  assert.deepEqual([second.data.attempt, second.data.resume], [2, true])
  assertInOrder(
    entries.map((e) => e.kind),
    ['outbox.failed', 'outbox.sent'],
  )
  await hub.close()
})

test('status is clean after work goes through normally', async () => {
  const { hub } = setup()
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  const ticket = hub.tickets()[0]
  assert.deepEqual(hub.status(), {
    code: 0,
    items: [
      {
        kind: 'ticket_needs_person',
        ticketId: ticket.id,
        phase: 'person/review',
        title: ticket.title,
      },
    ],
  })
  await hub.close()
})

test('status reports a reply that could not be delivered as a component error', async () => {
  const github = new FakeGitHub()
  github.failNext = 1
  github.failStatus = 403
  const { hub } = setup({
    github,
    agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456')),
  })
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  const status = hub.status()
  assert.equal(status.code, 2)
  assert.deepEqual(
    status.items.filter((i) => i.kind === 'outbox_gave_up').map((i) => [i.kind, i.ticketId]),
    [['outbox_gave_up', hub.tickets()[0].id]],
  )
  assert.match(String(status.items.find((i) => i.kind === 'outbox_gave_up')?.error), /403/)
  await hub.close()
})

test('status does not report gave-up outbox/effects for tickets that are already archived', async () => {
  const github = new FakeGitHub()
  github.failNext = 1
  github.failStatus = 403
  // A dropped report archives the ticket immediately; the undeliverable reply is closed
  // history, not a live component error a person can still act on.
  const { hub } = setup({
    github,
    agent: new ScriptedAgent(() => [{ type: 'report', status: 'dropped' }]),
  })
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  const status = hub.status()
  assert.equal(status.items.filter((i) => i.kind === 'outbox_gave_up').length, 0)
  await hub.close()
})

test('work no profile may take goes to the asker with the reasons, and nothing runs on a provider the data may not reach', async () => {
  const agent = new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456'))
  const { hub, github } = setup({
    settings: { ...DEFAULT_SETTINGS, sources: { github: { default: 'company' } } },
    executor: new Runner({
      agents: { openrouter: agent },
      profiles: [
        {
          id: 'openrouter',
          agent: 'claude_code',
          provider: { name: 'openrouter', kind: 'approved_saas' },
          satisfies: ['coder.high'],
          capabilities: ['tools:write'],
        },
      ],
      workRoot: tempDbPath() + '.work',
    }),
  })
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  const ticket = hub.tickets()[0]
  const unplaced = hub.status().items.filter((i) => i.kind === 'assignment_unplaced')
  assert.deepEqual(
    unplaced.map((i) => [i.ticketId, i.reasons]),
    [[ticket.id, ['openrouter:provider_not_allowed']]],
  )
  assert.equal(ticket.phase, 'person/answer')
  assert.match(
    github.comments.at(-1)!.body,
    /No profile on this machine may take .*provider_not_allowed/,
  )
  assert.equal(agent.starts.length, 0)
  await hub.close()
})

test('a hub whose profiles cannot do the default or the review class refuses to start', () => {
  const coder = {
    id: 'coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  }
  const executor = (profiles: (typeof coder)[]) =>
    new Runner({
      agents: { coder: new ScriptedAgent(() => []) },
      profiles,
      workRoot: tempDbPath() + '.work',
    })

  assert.throws(
    () => setup({ executor: executor([{ ...coder, satisfies: ['other'] }]) }),
    /no profile in workers\.yaml can do default_class coder\.high/,
  )
  assert.throws(
    () =>
      setup({
        settings: {
          ...DEFAULT_SETTINGS,
          review: { capability: 'reviewer.readonly', maxRounds: 2 },
        },
        executor: executor([coder]),
      }),
    /no profile in workers\.yaml can do review\.capability reviewer\.readonly/,
  )
})

test('a hub with roles.yaml refuses to start when role workers, model provider, or reviewer role rules are violated', () => {
  const coder = {
    id: 'coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  }
  const reviewer = {
    id: 'rev',
    agent: 'codex',
    provider: { name: 'openai', kind: 'approved_saas' },
    satisfies: ['reviewer.readonly'],
    capabilities: ['tools:readonly'],
  }
  const executor = (profiles: (typeof coder)[]) =>
    new Runner({
      agents: Object.fromEntries(profiles.map((p) => [p.id, new ScriptedAgent(() => [])])),
      profiles,
      workRoot: tempDbPath() + '.work',
    })
  const settings = {
    ...DEFAULT_SETTINGS,
    placement: {
      ...DEFAULT_SETTINGS.placement,
      classes: {
        ...DEFAULT_SETTINGS.placement.classes,
        'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['tools:write'] },
      },
    },
    review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
  }
  const baseRole = (over: Record<string, unknown> = {}) => ({
    name: 'coder',
    prompt: 'code',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['coder'],
    collaboration: 'review' as const,
    ...over,
  })
  const revRole = (over: Record<string, unknown> = {}) => ({
    name: 'reviewer',
    prompt: 'review',
    model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
    workers: ['rev'],
    collaboration: 'solo' as const,
    ...over,
  })

  assert.throws(
    () =>
      setup({
        settings,
        executor: executor([coder, reviewer]),
        roles: [baseRole({ workers: ['ghost'] }), revRole()],
      }),
    /role coder: unknown worker profile ghost/,
  )
  assert.throws(
    () =>
      setup({
        settings: {
          ...settings,
          placement: {
            ...settings.placement,
            dataClasses: { levels: ['company'], providers: { company: ['private'] } },
          },
        },
        executor: executor([
          { ...coder, provider: { name: 'corp', kind: 'private' } },
          { ...reviewer, provider: { name: 'corp', kind: 'private' } },
        ]),
        roles: [baseRole(), revRole()],
      }),
    /role coder: model provider .* is not allowed for any data class/,
  )
  assert.throws(
    () => setup({ settings, executor: executor([coder, reviewer]), roles: [baseRole()] }),
    /review\.role reviewer not found in roles\.yaml/,
  )
  assert.throws(
    () =>
      setup({
        settings,
        executor: executor([coder, reviewer]),
        roles: [baseRole(), revRole({ collaboration: 'delegate' })],
      }),
    /review\.role reviewer must have collaboration: solo/,
  )
  assert.throws(
    () =>
      setup({
        settings,
        executor: executor([coder, reviewer]),
        roles: [baseRole(), revRole({ workers: ['coder'] })],
      }),
    /review\.role reviewer has no worker profile that can do reviewer\.readonly/,
  )
})

test('status flags a running agent that has gone quiet for half an hour', async () => {
  let t = 1_000_000
  const quiet = new ScriptedAgent(() => [])
  quiet.events = async function* (): AsyncIterable<AgentEvent> {
    yield { type: 'text', text: 'thinking' }
    await new Promise(() => {})
  }
  const { hub } = setup({ agent: quiet, now: () => t })
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain({ untilRunning: true })
  assert.equal(hub.status().code, 0)

  t += 31 * 60_000
  const status = hub.status()

  assert.equal(status.code, 2)
  assert.deepEqual(
    status.items.map((i) => [i.kind, i.ticketId]),
    [['assignment_silent', hub.tickets()[0].id]],
  )
  assert.equal(status.items[0].silentMs, 31 * 60_000)
  await hub.close()
})

test('status keeps reporting assignment_silent after stall sweep records ticket.stalled', async () => {
  let t = 1_000_000
  const quiet = new ScriptedAgent(() => [])
  quiet.events = async function* (): AsyncIterable<AgentEvent> {
    yield { type: 'text', text: 'thinking' }
    await new Promise(() => {})
  }
  const { hub } = setup({ agent: quiet, now: () => t })
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain({ untilRunning: true })

  t += 31 * 60_000
  await hub.drain({ untilRunning: true })
  const ticketId = hub.tickets()[0].id
  assert.ok(hub.trace(ticketId).entries.some((e) => e.kind === 'ticket.stalled'))

  const status = hub.status()
  assert.equal(status.code, 2)
  assert.deepEqual(
    status.items.map((i) => [i.kind, i.ticketId]),
    [['assignment_silent', ticketId]],
  )
  assert.equal(status.items[0].silentMs, 31 * 60_000)
  await hub.close()
})

test("trace shows each run's archive, duration and exit codes when it ends", async () => {
  const { hub } = setup()
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  const ended = hub.trace(hub.tickets()[0].id).entries.find((e) => e.kind === 'assignment.ended')!

  assert.match(ended.data.archive, new RegExp(`\\.runs/${ended.assignmentId}$`))
  assert.equal(typeof ended.data.durationMs, 'number')
  assert.deepEqual([ended.data.repairs, ended.data.exitCodes], [0, []])
  await hub.close()
})

test('hub pause switch halts actions while keeping status updated, and resumes cleanly', async () => {
  const { hub, agent } = setup()
  hub.setPaused('admin', true, 'maintenance')
  assert.deepEqual(
    hub.status().items.find((i) => i.kind === 'hub_paused'),
    { kind: 'hub_paused', by: 'admin', reason: 'maintenance' },
  )

  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()
  assert.equal(agent.starts.length, 0)

  hub.setPaused('admin', false)
  await hub.drain()
  assert.equal(agent.starts.length, 1)
  assert.equal(
    hub.status().items.some((i) => i.kind === 'hub_paused'),
    false,
  )
  await hub.close()
})

test('usage deduplicates cumulative session totals across resumed runs, and metrics summarizes activity', async () => {
  const agent = new ScriptedAgent((_ctx, n): AgentEvent[] => [
    { type: 'text', text: 'working' },
    // Run 1 spends 100 in / 50 out ($0.01); Run 2 resumes the session and reports cumulative 250 in / 120 out ($0.025).
    {
      type: 'usage',
      inputTokens: n === 1 ? 100 : 250,
      outputTokens: n === 1 ? 50 : 120,
      costUsd: n === 1 ? 0.01 : 0.025,
      cumulative: true,
    },
    {
      type: 'report',
      status: n === 1 ? 'waiting' : 'ready',
      summary: n === 1 ? 'Question?' : 'Done',
    },
    { type: 'turn_end' },
  ])
  const { hub } = setup({ agent })
  hub.receive(issueComment({ commentId: 50, body: '@superagent fix this' }))
  await hub.drain()
  hub.receive(issueComment({ commentId: 51, body: 'here is the answer' }))
  await hub.drain()

  const u = hub.usage()
  assert.equal(u.runs, 2)
  assert.equal(u.inputTokens, 250, 'cumulative session usage is not summed twice')
  assert.equal(u.outputTokens, 120)
  assert.equal(u.costUsd, 0.025)
  assert.equal(u.tickets.length, 1)
  assert.equal(u.tickets[0].ticketId, hub.tickets()[0].id)

  const m = hub.metrics()
  assert.equal(m.tickets.total, 1)
  assert.equal(m.tickets.open, 0)
  assert.equal(m.tickets.ended, 1)
  assert.equal(m.tickets.archived, 0)
  assert.equal(m.assignments.runs, 2)
  assert.equal(m.usage.inputTokens, 250)
  assert.equal(hub.archiveTicket(hub.tickets()[0].id, { login: 'alice', admin: false }), 'archived')
  assert.deepEqual(hub.metrics().tickets, { total: 1, open: 0, ended: 0, archived: 1 })
  await hub.close()
})

test('feedback labels attach to decisions, and replay spots changes and regressions against a new policy', async () => {
  const clock = { now: new Date(2026, 10, 9, 7, 30).getTime() }
  const { hub } = setup({
    now: () => clock.now,
    cron: [
      { job: 'daily-digest', at: ['08:00'] },
      { job: 'noisy-alert', at: ['08:00'] },
    ],
    rules: [
      {
        id: 'digest',
        instruction: 'Summarize.',
        match: { source: 'cron', job: 'daily-digest' },
        owner: 'alice',
        mode: 'auto',
      },
      {
        id: 'noisy',
        instruction: 'Triage alert.',
        match: { source: 'cron', job: 'noisy-alert' },
        owner: 'alice',
        mode: 'auto',
      },
    ],
  })
  await hub.drain()
  clock.now += 3600_000
  await hub.drain()

  const decisions = hub.decisions()
  assert.equal(decisions.length, 2)
  const digestTrigger = decisions.find((d) => d.candidate.meta.job === 'daily-digest')!.triggerId
  const noisyTrigger = decisions.find((d) => d.candidate.meta.job === 'noisy-alert')!.triggerId

  // Label daily-digest as `correct` and noisy-alert as `false_wake`.
  assert.ok(hub.addFeedback(digestTrigger, 'correct', 'alice'))
  assert.ok(hub.addFeedback(noisyTrigger, 'false_wake', 'alice', 'too chatty'))

  // Policy 1: turns off `noisy` and keeps `digest` -> 1 change, 0 regressions (fixes false_wake).
  const fixed = hub.replay([
    {
      id: 'digest',
      instruction: 'Summarize.',
      match: { source: 'cron', job: 'daily-digest' },
      owner: 'alice',
      mode: 'auto',
    },
    {
      id: 'noisy',
      instruction: 'Triage alert.',
      match: { source: 'cron', job: 'noisy-alert' },
      owner: 'alice',
      mode: 'off',
    },
  ])
  assert.equal(fixed.changed, 1)
  assert.equal(fixed.regressions, 0)
  assert.equal(fixed.items.find((i) => i.triggerId === noisyTrigger)?.verdict, 'fixed_false_wake')

  // Policy 2: accidentally breaks `digest` as well -> regression on `correct`.
  const broken = hub.replay([
    {
      id: 'digest',
      instruction: 'Summarize.',
      match: { source: 'cron', job: 'daily-digest' },
      owner: 'alice',
      mode: 'observe',
    },
  ])
  assert.equal(broken.regressions, 1)
  assert.equal(broken.items.find((i) => i.triggerId === digestTrigger)?.verdict, 'regressed')
  await hub.close()
})

test('decision_log records decided / wont_do rulings and injects matching rulings into agent context.json without duplicating on retry', async () => {
  const { readFileSync } = await import('node:fs')
  const clock = { now: 1_000_000 }
  let runs = 0
  const agent = new ScriptedAgent(() =>
    ++runs === 1
      ? [{ type: 'error', message: 'boom', kind: 'transient' }]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', pr: 'https://github.com/acme/app/pull/456' },
        ],
  )
  const { hub } = setup({ agent, now: () => clock.now })
  hub.recordDecision({
    kind: 'decided',
    topic: 'db',
    quote: 'Stick to SQLite in single-node mode.',
    by: 'alice',
  })
  hub.recordDecision({
    kind: 'wont_do',
    topic: 'orm',
    quote: 'Do not introduce an ORM.',
    by: 'alice',
    scope: 'acme/*',
  })
  hub.recordDecision({
    kind: 'decided',
    topic: 'other',
    quote: 'Unrelated repo rule.',
    by: 'alice',
    scope: 'other/*',
  })

  assert.equal(hub.decisionLog().length, 3)
  assert.equal(hub.decisionLog({ scope: 'acme/app' }).length, 2)
  assert.equal(hub.decisionLog({ topic: 'orm' }).length, 1)

  hub.receive(issueComment({ repo: 'acme/app', body: '@superagent add persistence' }))
  await hub.drain()
  clock.now += 10 * 60_000
  await hub.drain()

  assert.equal(agent.starts.length, 2)
  for (const s of agent.starts) {
    const ctx = JSON.parse(readFileSync(s.contextFile, 'utf8')) as {
      items: { source: string; title?: string; text: string }[]
    }
    const rulings = ctx.items.filter((c) => c.source === 'decision_log')
    assert.equal(rulings.length, 2, 'rulings are not duplicated on retry')
    assert.match(rulings[0].title ?? '', /\[decided\] db/)
    assert.equal(rulings[0].text, 'Stick to SQLite in single-node mode.')
    assert.match(rulings[1].title ?? '', /\[wont_do\] orm/)
    assert.equal(rulings[1].text, 'Do not introduce an ORM.')
  }
  await hub.close()
})

test('analyzeRunArchive extracts timing breakdown, sanitized effects, and steps across claude/codex/pi streams', async () => {
  const { mkdtempSync, writeFileSync, rmSync } = await import('node:fs')
  const { join } = await import('node:path')
  const { tmpdir } = await import('node:os')
  const { analyzeRunArchive } = await import('../../src/hub/inspect/run-analysis.ts')

  const dir = mkdtempSync(join(tmpdir(), 'sa-run-analysis-'))
  try {
    // 1. Claude Code stream-json with thinking, Read, Edit, Bash (failed), and text
    writeFileSync(join(dir, 'summary.json'), JSON.stringify({ durationMs: 10_000 }))
    const claudeLines = [
      JSON.stringify({ type: 'superagent.turn', purpose: 'work', at: 1000 }),
      JSON.stringify({
        type: 'assistant',
        at: 4000,
        message: {
          content: [
            { type: 'thinking', thinking: 'SECRET_UNTRUSTED_THOUGHT' },
            { type: 'tool_use', id: 'tu-1', name: 'Read', input: { file_path: 'src/app.ts' } },
            {
              type: 'tool_use',
              id: 'tu-2',
              name: 'Edit',
              input: { file_path: 'src/app.ts', new_string: 'SECRET_FILE_BODY' },
            },
            {
              type: 'tool_use',
              id: 'tu-3',
              name: 'Bash',
              input: { command: 'npm test\necho second-line' },
            },
          ],
        },
      }),
      JSON.stringify({
        type: 'user',
        at: 6000,
        message: {
          content: [
            { type: 'tool_result', tool_use_id: 'tu-3', is_error: true, content: 'SECRET_STDERR' },
          ],
        },
      }),
      JSON.stringify({
        type: 'assistant',
        at: 11000,
        message: { content: [{ type: 'text', text: 'Done!' }] },
      }),
    ]
    writeFileSync(join(dir, 'stream.jsonl'), claudeLines.join('\n') + '\n')

    const claudeRes = (await analyzeRunArchive(dir))!
    assert.ok(claudeRes)
    assert.equal(claudeRes.timingBreakdown.totalMs, 10_000)
    const sum =
      claudeRes.timingBreakdown.generationMs +
      claudeRes.timingBreakdown.readSearchMs +
      claudeRes.timingBreakdown.commandMs +
      claudeRes.timingBreakdown.toolMs
    assert.equal(sum, 10_000)
    assert.equal(claudeRes.stepCount, 5)
    assert.deepEqual(
      claudeRes.effects.map((e) => [e.kind, e.target, !!e.failed, e.count]),
      [
        ['fs.read', 'src/app.ts', false, 1],
        ['fs.write', 'src/app.ts', false, 1],
        ['shell', 'npm test', true, 1],
      ],
    )
    const serialized = JSON.stringify(claudeRes)
    assert.equal(serialized.includes('SECRET_UNTRUSTED_THOUGHT'), false)
    assert.equal(serialized.includes('SECRET_FILE_BODY'), false)
    assert.equal(serialized.includes('SECRET_STDERR'), false)

    // 2. Codex + pi lines without timestamps fall back proportionally to summary durationMs
    const mixedLines = [
      JSON.stringify({
        type: 'item.completed',
        item: { type: 'command_execution', command: 'cargo test', exit_code: 1 },
      }),
      JSON.stringify({ type: 'item.completed', item: { type: 'file_change', path: 'lib.rs' } }),
      JSON.stringify({
        type: 'tool_execution_start',
        toolCallId: 'p1',
        toolName: 'grep',
        args: { pattern: 'foo' },
      }),
      JSON.stringify({ type: 'tool_execution_end', toolCallId: 'p1', isError: false }),
      JSON.stringify({
        type: 'message_end',
        message: { role: 'assistant', content: [{ type: 'text', text: 'ok' }] },
      }),
    ]
    writeFileSync(join(dir, 'stream.jsonl'), mixedLines.join('\n') + '\n')
    const mixedRes = (await analyzeRunArchive(dir))!
    assert.equal(
      mixedRes.timingBreakdown.generationMs +
        mixedRes.timingBreakdown.readSearchMs +
        mixedRes.timingBreakdown.commandMs +
        mixedRes.timingBreakdown.toolMs,
      10_000,
    )
    assert.deepEqual(
      mixedRes.effects.map((e) => [e.kind, e.target, !!e.failed]),
      [
        ['shell', 'cargo test', true],
        ['fs.write', 'lib.rs', false],
        ['fs.read', 'foo', false],
      ],
    )

    // 3. Claude Code ISO string timestamps attribute tool_result elapsed time to tool bucket,
    // and system api_retry + synthetic is_api_error_message are labeled as failed retry/error steps.
    writeFileSync(join(dir, 'summary.json'), JSON.stringify({ durationMs: 5_000 }))
    const isoLines = [
      JSON.stringify({ type: 'system', subtype: 'init', timestamp: '2026-11-26T10:00:00.000Z' }),
      JSON.stringify({
        type: 'assistant',
        timestamp: '2026-11-26T10:00:02.000Z',
        message: {
          content: [
            { type: 'tool_use', id: 'tu-bash', name: 'Bash', input: { command: 'npm test' } },
          ],
        },
      }),
      JSON.stringify({
        type: 'user',
        timestamp: '2026-11-26T10:00:04.000Z',
        message: { content: [{ type: 'tool_result', tool_use_id: 'tu-bash', is_error: false }] },
      }),
      JSON.stringify({
        type: 'system',
        subtype: 'api_retry',
        status: 529,
        timestamp: '2026-11-26T10:00:04.500Z',
      }),
      JSON.stringify({
        type: 'assistant',
        timestamp: '2026-11-26T10:00:05.000Z',
        is_api_error_message: true,
        api_error_status: 529,
        message: { model: '<synthetic>', content: [{ type: 'text', text: 'overloaded' }] },
      }),
    ]
    writeFileSync(join(dir, 'stream.jsonl'), isoLines.join('\n') + '\n')
    const isoRes = (await analyzeRunArchive(dir))!
    assert.equal(isoRes.timingBreakdown.commandMs, 2000)
    assert.equal(isoRes.timingBreakdown.generationMs, 3000)
    assert.deepEqual(
      isoRes.steps.map((s) => [s.label, !!s.failed]),
      [
        ['Bash: npm test', false],
        ['API 重试 (529)', true],
        ['API 错误响应 (529)', true],
      ],
    )
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('analyzeRunArchive caches parsed archives, clones results, updates fallbackDurationMs, and invalidates on append', async () => {
  const { appendFileSync, mkdtempSync, rmSync, writeFileSync } = await import('node:fs')
  const { join } = await import('node:path')
  const { tmpdir } = await import('node:os')
  const { analyzeRunArchive, clearRunAnalysisCache, getRunAnalysisCacheStats } =
    await import('../../src/hub/inspect/run-analysis.ts')

  clearRunAnalysisCache()
  const dir = mkdtempSync(join(tmpdir(), 'sa-run-analysis-cache-'))
  try {
    // Missing archive is not cached.
    assert.equal(await analyzeRunArchive(join(dir, 'missing'), 2000), undefined)
    assert.equal(getRunAnalysisCacheStats().size, 0)

    // Live run with stream.jsonl only (no summary.json) and no timestamps.
    const line1 = JSON.stringify({
      type: 'assistant',
      message: {
        content: [
          { type: 'tool_use', id: 'tu-1', name: 'Read', input: { file_path: 'src/a.ts' } },
          { type: 'text', text: 'working' },
        ],
      },
    })
    writeFileSync(join(dir, 'stream.jsonl'), `${line1}\n`)

    const first = (await analyzeRunArchive(dir, 1000))!
    assert.ok(first)
    assert.equal(first.timingBreakdown.totalMs, 1000)
    assert.equal(first.stepCount, 2)
    assert.equal(first.effects.length, 1)
    assert.equal(getRunAnalysisCacheStats().misses, 1)
    assert.equal(getRunAnalysisCacheStats().hits, 0)

    // Mutate returned objects to ensure cache entries are isolated via cloning.
    first.timingBreakdown.totalMs = 999_999
    first.effects[0].count = 999
    first.effects.push({ kind: 'shell', target: 'injected', count: 1 })
    first.steps[0].label = 'MUTATED'
    first.steps.push({ index: 99, kind: 'text', label: 'injected' })

    // Second call hits cache and returns unmutated data.
    const second = (await analyzeRunArchive(dir, 1000))!
    assert.equal(getRunAnalysisCacheStats().hits, 1)
    assert.equal(getRunAnalysisCacheStats().misses, 1)
    assert.equal(second.timingBreakdown.totalMs, 1000)
    assert.equal(second.effects.length, 1)
    assert.equal(second.effects[0].count, 1)
    assert.equal(second.steps.length, 2)
    assert.equal(second.steps[0].label, 'Read src/a.ts')

    // Changing fallbackDurationMs recomputes timingBreakdown in O(1) without reparsing stream.jsonl.
    const third = (await analyzeRunArchive(dir, 4000))!
    assert.equal(getRunAnalysisCacheStats().hits, 2)
    assert.equal(getRunAnalysisCacheStats().misses, 1)
    assert.equal(third.timingBreakdown.totalMs, 4000)
    assert.equal(
      third.timingBreakdown.generationMs +
        third.timingBreakdown.readSearchMs +
        third.timingBreakdown.commandMs +
        third.timingBreakdown.toolMs,
      4000,
    )

    // Appending to stream.jsonl invalidates the cached entry via stat fingerprint change.
    const line2 = JSON.stringify({
      type: 'assistant',
      message: {
        content: [{ type: 'tool_use', id: 'tu-2', name: 'Bash', input: { command: 'npm test' } }],
      },
    })
    appendFileSync(join(dir, 'stream.jsonl'), `${line2}\n`)

    const fourth = (await analyzeRunArchive(dir, 5000))!
    assert.equal(getRunAnalysisCacheStats().misses, 2)
    assert.equal(fourth.stepCount, 3)
    assert.equal(fourth.timingBreakdown.totalMs, 5000)
    assert.equal(
      fourth.effects.some((e) => e.kind === 'shell' && e.target === 'npm test'),
      true,
    )

    // Adding summary.json invalidates the cached entry and overrides fallbackDurationMs.
    writeFileSync(join(dir, 'summary.json'), JSON.stringify({ durationMs: 9000 }))
    const fifth = (await analyzeRunArchive(dir, 5000))!
    assert.equal(getRunAnalysisCacheStats().misses, 3)
    assert.equal(fifth.timingBreakdown.totalMs, 9000)

    // Removing archive files evicts the cached entry and returns undefined.
    rmSync(join(dir, 'stream.jsonl'))
    rmSync(join(dir, 'summary.json'))
    assert.equal(await analyzeRunArchive(dir, 5000), undefined)
    assert.equal(getRunAnalysisCacheStats().size, 0)
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('metrics().attention tracks human interventions, readable volume, and round-1 review rate', async () => {
  const { openStore } = await import('../../src/hub/store/db.ts')
  const { insertUserQuestion } = await import('../../src/hub/repos/questions.ts')
  const { insertJournalEntry } = await import('../../src/hub/repos/journal.ts')
  const dbPath = tempDbPath()
  let n = 0
  const agent = new ScriptedAgent(() => [
    { type: 'session', ref: 'S-att' },
    {
      type: 'report',
      status: ++n === 1 ? 'waiting' : 'ready',
      summary: n === 1 ? 'Need input?' : 'All done!',
    },
    { type: 'turn_end' },
  ])
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
  })
  hub.receive(issueComment({ commentId: 200, body: '@superagent fix bug' }))
  await hub.drain()
  const ticketId = hub.tickets()[0].id

  // Initial trigger must not count as a follow-up intervention.
  const beforeFollowup = hub.metrics().attention
  assert.equal(beforeFollowup.humanFollowups, 0)
  assert.equal(beforeFollowup.answeredQuestions, 0)
  assert.equal(beforeFollowup.humanInterventions, 0)
  assert.ok(beforeFollowup.deliveredMessages > 0)
  assert.ok(beforeFollowup.humanReadChars > 0)
  assert.ok(beforeFollowup.humanReadTokensEst > 0)
  assert.equal(beforeFollowup.firstPassReviewRate, null)

  // One human follow-up comment increments humanFollowups by 1.
  hub.receive(issueComment({ commentId: 201, body: 'please use option A' }))
  await hub.drain()

  // Seed one answered human question + round-1/round-2 review verdicts directly via store repos.
  const db = openStore(dbPath)
  try {
    insertUserQuestion(db, {
      id: 'q-att-1',
      callerKind: 'router',
      targetKind: 'human',
      ticketId,
      channelTo: 'main',
      initiator: 'alice',
      questions: [{ id: 'q1', prompt: 'Approve deploy?' }],
      createdAt: 1000,
    })
    db.prepare(
      "UPDATE user_question SET status = 'answered', answered_by = 'alice', answered_at = 2000 WHERE id = 'q-att-1'",
    ).run()
    insertJournalEntry(db, {
      at: 1000,
      kind: 'review.verdict',
      ticketId,
      data: { round: 1, verdict: 'approve' },
    })
    insertJournalEntry(db, {
      at: 1100,
      kind: 'review.verdict',
      ticketId,
      data: { round: 1, verdict: 'changes' },
    })
    // Round-2 verdict must NOT affect round-1 firstPassReviewRate.
    insertJournalEntry(db, {
      at: 1200,
      kind: 'review.verdict',
      ticketId,
      data: { round: 2, verdict: 'approve' },
    })
  } finally {
    db.close()
  }

  const after = hub.metrics().attention
  assert.equal(after.humanFollowups, 1)
  assert.equal(after.answeredQuestions, 1)
  assert.equal(after.humanInterventions, 2)
  assert.equal(after.interventionsPerTicket, 2)
  assert.deepEqual(after.firstPassReviews, { approved: 1, total: 2 })
  assert.equal(after.firstPassReviewRate, 0.5)
  await hub.close()
})

test('metrics() preserves exact parity across cold/warm calls, cumulative sessions, null ticket_id errors, and outbox fallback', async () => {
  const { openStore } = await import('../../src/hub/store/db.ts')
  const { metrics, usage } = await import('../../src/hub/inspect/usage.ts')
  const { insertConversationEntry } = await import('../../src/hub/repos/conversations.ts')
  const { insertOutbox } = await import('../../src/hub/repos/effects.ts')
  const { insertJournalEntry } = await import('../../src/hub/repos/journal.ts')
  const { estimateTokens } = await import('../../src/protocol/context.ts')

  const db = openStore(':memory:')
  try {
    const ctx = { db, now: () => 10_000 }

    // Seed sent outbox message before any main conversation entry exists.
    const outboxId = insertOutbox(
      db,
      'T-1',
      { source: 'cli', target: 'main' },
      'outbox fallback text',
      1000,
    )
    db.prepare('UPDATE outbox SET sent = 1 WHERE id = ?').run(outboxId)

    db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, created_at) VALUES ('T-1', 't1', 'm1', '{}', 1000), ('T-2', 't2', 'm2', '{}', 1000)",
    ).run()
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at)
       VALUES ('A-1', 'T-1', 'ended', 'work', 'p', 'S-shared', 1000),
              ('A-2', 'T-1', 'ended', 'work', 'p', 'S-shared', 2000),
              ('A-3', 'T-2', 'ended', 'work', 'p', 'S-shared', 3000),
              ('A-4', 'T-2', 'ended', 'work', 'p', NULL, 4000)`,
    ).run()

    // Cumulative session on T-1 updated twice; same session ID on T-2 must be tracked separately.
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
    // Cumulative flag with null session_ref falls back to direct accumulation.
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
    // Error row with NULL ticket_id must increment assignments.errors without affecting runs/usage.
    insertJournalEntry(db, {
      at: 4500,
      kind: 'assignment.ended',
      data: {
        outcome: 'error',
        durationMs: 999,
        usage: { inputTokens: 999, outputTokens: 999, costUsd: 9.99 },
      },
    })
    insertJournalEntry(db, { at: 4600, kind: 'retry.scheduled', ticketId: 'T-1', data: {} })
    insertJournalEntry(db, { at: 4700, kind: 'outbox.sent', ticketId: 'T-1', data: {} })
    insertJournalEntry(db, { at: 4800, kind: 'outbox.failed', ticketId: 'T-1', data: {} })

    const cold = metrics(ctx)
    const warm = metrics(ctx)
    const u = usage(ctx)
    assert.deepEqual(warm, cold)
    assert.equal(cold.assignments.runs, u.runs)
    assert.equal(cold.assignments.durationMs, u.durationMs)
    assert.equal(cold.assignments.errors, 2)
    assert.equal(cold.assignments.retries, 1)
    assert.equal(cold.assignments.gaveUp, 0)
    assert.equal(cold.outbox.sent, 1)
    assert.equal(cold.outbox.failed, 1)
    assert.equal(cold.outbox.gaveUp, 0)
    assert.deepEqual(cold.usage, {
      inputTokens: u.inputTokens,
      outputTokens: u.outputTokens,
      costUsd: u.costUsd,
    })
    assert.equal(cold.usage.inputTokens, 365)
    assert.equal(cold.usage.outputTokens, 75)
    assert.equal(cold.usage.costUsd, 0.398889)
    // Outbox fallback active when deliveredMessages is 0.
    assert.equal(cold.attention.deliveredMessages, 1)
    assert.equal(cold.attention.humanReadChars, 'outbox fallback text'.length)
    assert.equal(cold.attention.humanReadTokensEst, estimateTokens('outbox fallback text'))

    // Once a user-facing main conversation message arrives, switch from outbox fallback to conversation texts.
    insertConversationEntry(
      db,
      { speaker: 'router', to: 'main', text: 'hello human' } as never,
      5000,
    )
    const afterConv = metrics(ctx)
    assert.equal(afterConv.attention.deliveredMessages, 1)
    assert.equal(afterConv.attention.humanReadChars, 'hello human'.length)
    assert.equal(afterConv.attention.humanReadTokensEst, estimateTokens('hello human'))
  } finally {
    db.close()
  }
})

test('metrics() observes incremental writes from a second SQLite connection', async () => {
  const { openStore } = await import('../../src/hub/store/db.ts')
  const { metrics, usage } = await import('../../src/hub/inspect/usage.ts')
  const { insertConversationEntry } = await import('../../src/hub/repos/conversations.ts')
  const { insertJournalEntry } = await import('../../src/hub/repos/journal.ts')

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
    insertConversationEntry(db1, { speaker: 'router', to: 'main', text: 'first' } as never, 1000)

    const m1 = metrics({ db: db1, now: () => 2000 })
    assert.equal(m1.assignments.runs, 1)
    assert.equal(m1.usage.inputTokens, 100)
    assert.equal(m1.attention.deliveredMessages, 1)
    assert.equal(m1.attention.humanReadChars, 'first'.length)

    // Write new rows through the second SQLite connection.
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
        outcome: 'error',
        durationMs: 200,
        usage: { inputTokens: 250, outputTokens: 30, costUsd: 0.03, cumulative: true },
      },
    })
    insertConversationEntry(db2, { speaker: 'router', to: 'main', text: 'second' } as never, 2000)

    const m2 = metrics({ db: db1, now: () => 3000 })
    const u2 = usage({ db: db1, now: () => 3000 })
    assert.equal(m2.assignments.runs, 2)
    assert.equal(m2.assignments.errors, 1)
    assert.equal(m2.assignments.durationMs, 300)
    assert.deepEqual(m2.usage, {
      inputTokens: u2.inputTokens,
      outputTokens: u2.outputTokens,
      costUsd: u2.costUsd,
    })
    assert.equal(m2.usage.inputTokens, 250)
    assert.equal(m2.attention.deliveredMessages, 2)
    assert.equal(m2.attention.humanReadChars, 'first'.length + 'second'.length)
  } finally {
    db2.close()
    db1.close()
  }
})

test('metrics() strips $.images, runs one grouped journal-kind query, skips hub_state scans, and reads zero old rows on warm calls', async () => {
  const { openStore } = await import('../../src/hub/store/db.ts')
  const { metrics } = await import('../../src/hub/inspect/usage.ts')
  const { insertConversationEntry } = await import('../../src/hub/repos/conversations.ts')
  const { insertJournalEntry } = await import('../../src/hub/repos/journal.ts')
  const { setState } = await import('../../src/hub/repos/kv.ts')

  const db = openStore(':memory:')
  try {
    const bigImage = 'X'.repeat(32 * 1024)
    db.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, created_at) VALUES ('T-1', 't1', 'm1', '{}', 1000)",
    ).run()
    setState(db, 'ticket_title:T-1', 'Title One')
    db.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, session_ref, created_at) VALUES ('A-1', 'T-1', 'ended', 'work', 'p', 'S-1', 1000)",
    ).run()
    insertJournalEntry(db, {
      at: 1000,
      kind: 'assignment.ended',
      ticketId: 'T-1',
      assignmentId: 'A-1',
      data: {
        outcome: 'ok',
        durationMs: 50,
        usage: { inputTokens: 10, outputTokens: 5, costUsd: 0.01 },
      },
    })
    insertJournalEntry(db, { at: 1100, kind: 'retry.scheduled', ticketId: 'T-1', data: {} })
    insertJournalEntry(db, { at: 1200, kind: 'outbox.sent', ticketId: 'T-1', data: {} })
    insertConversationEntry(
      db,
      {
        speaker: 'router',
        to: 'main',
        text: 'reply with image',
        images: [{ data: bigImage }],
      } as never,
      1300,
    )

    const recorded: { sql: string; rowCount: number; bodies: string[] }[] = []
    const origPrepare = db.prepare.bind(db)
    ;(db as unknown as { prepare: typeof db.prepare }).prepare = ((sql: string) => {
      const stmt = origPrepare(sql)
      const origAll = stmt.all.bind(stmt)
      const origGet = stmt.get.bind(stmt)
      stmt.all = ((...args: unknown[]) => {
        const rows = origAll(...(args as [])) as { body?: string }[]
        const bodies = /FROM\s+conversation\b/i.test(sql)
          ? rows.map((r) => (typeof r?.body === 'string' ? r.body : ''))
          : []
        recorded.push({ sql, rowCount: rows.length, bodies })
        return rows
      }) as typeof stmt.all
      stmt.get = ((...args: unknown[]) => {
        const row = origGet(...(args as []))
        recorded.push({ sql, rowCount: row ? 1 : 0, bodies: [] })
        return row
      }) as typeof stmt.get
      return stmt
    }) as typeof db.prepare

    try {
      // Cold call
      metrics({ db, now: () => 2000 })
      const coldQueries = [...recorded]
      const convQueriesCold = coldQueries.filter((q) => /FROM\s+conversation\b/i.test(q.sql))
      assert.equal(convQueriesCold.length, 1)
      assert.ok(convQueriesCold[0].sql.includes("json_remove(body, '$.images')"))
      assert.equal(convQueriesCold[0].rowCount, 1)
      assert.equal(convQueriesCold[0].bodies[0].includes(bigImage), false)

      const groupedJournalQueriesCold = coldQueries.filter(
        (q) => /FROM\s+journal\b/i.test(q.sql) && /GROUP\s+BY\s+kind/i.test(q.sql),
      )
      assert.equal(groupedJournalQueriesCold.length, 1)
      assert.equal(
        coldQueries.some((q) => /FROM\s+journal\s+WHERE\s+kind\s*=\s*\?/i.test(q.sql)),
        false,
      )
      assert.equal(
        coldQueries.some((q) => /FROM\s+hub_state\b/i.test(q.sql)),
        false,
      )
      assert.equal(
        coldQueries.some((q) => /SELECT\s+id,\s*session_ref\s+FROM\s+assignment\b/i.test(q.sql)),
        false,
      )

      // Warm call must read zero old conversation or assignment.ended rows
      recorded.length = 0
      metrics({ db, now: () => 2000 })
      const warmConv = recorded.filter((q) => /FROM\s+conversation\b/i.test(q.sql))
      const warmEnded = recorded.filter((q) => /assignment\.ended/i.test(q.sql))
      assert.equal(warmConv.length, 1)
      assert.equal(warmConv[0].rowCount, 0)
      assert.equal(warmEnded.length, 1)
      assert.equal(warmEnded[0].rowCount, 0)
      assert.equal(
        recorded.some((q) => /FROM\s+hub_state\b/i.test(q.sql)),
        false,
      )
    } finally {
      db.prepare = origPrepare
    }
  } finally {
    db.close()
  }
})

test('usage() and usageSummaryByTicket() preserve warm and incremental parity across shared sessions, null session_ref, null ticket_id, and zero-usage tickets', async () => {
  const { openStore } = await import('../../src/hub/store/db.ts')
  const { usage, usageSummaryByTicket } = await import('../../src/hub/inspect/usage.ts')
  const { insertJournalEntry } = await import('../../src/hub/repos/journal.ts')
  const { setState } = await import('../../src/hub/repos/kv.ts')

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

test('usage() and usageSummaryByTicket() observe incremental writes from a second SQLite connection', async () => {
  const { openStore } = await import('../../src/hub/store/db.ts')
  const { usage, usageSummaryByTicket } = await import('../../src/hub/inspect/usage.ts')
  const { insertJournalEntry } = await import('../../src/hub/repos/journal.ts')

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
    assert.equal(u2.runs, 2)
    assert.equal(u2.durationMs, 300)
    assert.equal(u2.inputTokens, 250)
    assert.equal(u2.outputTokens, 30)
    assert.equal(u2.costUsd, 0.03)
    assert.deepEqual(s2.get('T-1'), { totalTokens: 280, costUsd: 0.03 })
  } finally {
    db2.close()
    db1.close()
  }
})

test('warm unscoped usage() and usageSummaryByTicket() run one incremental query returning zero rows, skip full assignment scan, and scale flatly from 500 to 5,000 journal rows', async () => {
  const { performance } = await import('node:perf_hooks')
  const { openStore, tx } = await import('../../src/hub/store/db.ts')
  const { usage, usageSummaryByTicket } = await import('../../src/hub/inspect/usage.ts')
  const { insertJournalEntry } = await import('../../src/hub/repos/journal.ts')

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
