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
