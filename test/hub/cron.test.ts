import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { join } from 'node:path'
import { openHub, type HubOptions } from '../../src/hub/hub.ts'
import {
  parseCronExpression,
  previewNextRuns,
  validateCronJob,
  type CronJob,
} from '../../src/hub/services/cron.ts'
import { loadCronJobs, saveCronJobs } from '../../src/config/hub-files.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  defaultClientSources,
  AcceptAllMainSession,
  ScriptedAgent,
  tempDbPath,
} from '../support/fakes.ts'

const HOUR = 3600_000
// 2026-11-09 07:30 local time.
const START = new Date(2026, 10, 9, 7, 30).getTime()

function setup(
  over: Partial<HubOptions> = {},
  agent = new ScriptedAgent(() => [
    { type: 'text', text: 'x' },
    { type: 'report', status: 'ready', summary: 'Five articles worth reading' },
  ]),
) {
  const clock = { now: START }
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    allowlist: ['me'],
    sources: [],
    clientSources: defaultClientSources(),
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    now: () => clock.now,
    cron: [{ job: 'daily-digest', at: ['08:00'] }],
    rules: [
      {
        id: 'daily-digest',
        instruction: 'Pick five articles from my feeds and summarise them.',
        match: { source: 'cron', job: 'daily-digest' },
        owner: 'me',
        mode: 'auto',
      },
    ],
    ...over,
  })
  // What reached the CLI inbox (the cron runs' channel until a chat Source exists).
  const sent = () => {
    const db = new DatabaseSync(dbPath, { readOnly: true })
    const rows = db.prepare('SELECT body FROM cli_message ORDER BY id').all() as { body: string }[]
    db.close()
    return rows.map((r) => r.body)
  }
  return { hub, clock, agent, sent }
}

test("a cron job fires at its time, and an auto rule turns it into a ticket that runs the rule's instruction", async () => {
  const { hub, clock, agent } = setup()
  await hub.drain()
  assert.equal(hub.tickets().length, 0, 'nothing before 08:00')

  clock.now += HOUR
  await hub.drain()

  const [ticket] = hub.tickets()
  assert.equal(ticket.phase, 'ended')
  assert.equal(agent.starts.length, 1)
  assert.match(agent.starts[0].prompt, /Pick five articles from my feeds/)
  assert.match(agent.starts[0].prompt, /rule daily-digest/)
  const [decision] = hub.decisions()
  assert.equal(decision.decision, 'accept')
  assert.equal(decision.candidate.strength, 'inferred')
  assert.deepEqual(decision.candidate.rules, ['daily-digest'])
  assert.match(
    hub
      .trace(ticket.id)
      .entries.map((e) => e.kind)
      .join(' '),
    /ticket\.created/,
  )
  await hub.close()
})

test('a slot fires once, also across a restart; after downtime only the latest missed slot runs', async () => {
  const dbPath = tempDbPath()
  const clock = { now: START + HOUR }
  // clientSources wired
  const opts = (agent: ScriptedAgent): HubOptions => ({
    dbPath,
    allowlist: ['me'],
    sources: [],
    clientSources: defaultClientSources(),
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: dbPath + '.work' }),
    now: () => clock.now,
    cron: [{ job: 'daily-digest', at: ['08:00'] }],
    rules: [
      {
        id: 'daily-digest',
        instruction: 'Digest.',
        match: { source: 'cron', job: 'daily-digest' },
        owner: 'me',
        mode: 'auto',
      },
    ],
  })
  const ready = () =>
    new ScriptedAgent(() => [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', summary: 'ok' },
    ])
  // First seen after today's 08:00: today's slot is not owed.
  const first = openHub(opts(ready()))
  await first.drain()
  assert.equal(first.tickets().length, 0)
  clock.now += 24 * HOUR
  await first.drain()
  await first.drain()
  assert.equal(first.tickets().length, 1)
  await first.close()

  // Three days down: one catch-up run, not three.
  clock.now += 3 * 24 * HOUR
  const second = openHub(opts(ready()))
  await second.drain()
  assert.equal(second.tickets().length, 2)
  await second.close()
})

test('an observe rule records that it would accept, and starts nothing', async () => {
  const { hub, clock, agent } = setup({
    rules: [
      {
        id: 'daily-digest',
        instruction: 'Digest.',
        match: { source: 'cron', job: 'daily-digest' },
        owner: 'me',
        mode: 'observe',
      },
    ],
  })
  await hub.drain()
  clock.now += HOUR
  await hub.drain()

  assert.equal(hub.tickets().length, 0)
  assert.equal(agent.starts.length, 0)
  const [decision] = hub.decisions()
  assert.equal(decision.decision, 'ignore')
  assert.equal(decision.note, 'would_accept')
  assert.deepEqual(decision.candidate.rules, ['daily-digest'])
  await hub.close()
})

test('a scheduled run no rule covers is not admitted, and says why', async () => {
  const { hub, clock } = setup({
    rules: [
      {
        id: 'other',
        instruction: 'x',
        match: { source: 'cron', job: 'weekly' },
        owner: 'me',
        mode: 'auto',
      },
    ],
  })
  await hub.drain()
  clock.now += HOUR
  await hub.drain()

  assert.equal(hub.tickets().length, 0)
  const trigger = hub.trace(
    `cron:daily-digest:${new Date(START + HOUR / 2).toISOString().slice(0, 19)}`,
  )
  assert.match(JSON.stringify(trigger.entries), /not_admitted/)
  assert.equal(hub.why(trigger.triggerId ?? '').reason, 'no_rule')
  await hub.close()
})

test('a ready report with a deliverable delivers it to the person; tell: needed keeps a plain ready quiet', async () => {
  const deliverable = {
    title: 'Reading for Monday',
    body: '1. Lease-based scheduling\n2. Why queues stall',
    links: ['https://example.com/a', 'https://example.com/b'],
  }
  const loud = setup(
    {},
    new ScriptedAgent(() => [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', summary: 'Five articles', deliverable },
    ]),
  )
  await loud.hub.drain()
  loud.clock.now += HOUR
  await loud.hub.drain()
  const sent = loud.sent().join('\n---\n')
  assert.match(
    sent,
    /Reading for Monday[\s\S]*Lease-based scheduling[\s\S]*https:\/\/example\.com\/b/,
  )
  await loud.hub.close()

  const quiet = setup({
    rules: [
      {
        id: 'daily-digest',
        instruction: 'Digest.',
        match: { source: 'cron', job: 'daily-digest' },
        owner: 'me',
        mode: 'auto',
        tell: 'needed',
      },
    ],
  })
  await quiet.hub.drain()
  quiet.clock.now += HOUR
  await quiet.hub.drain()
  const [ticket] = quiet.hub.tickets()
  assert.equal(ticket.phase, 'ended')
  assert.deepEqual(quiet.sent(), [])
  await quiet.hub.close()
})

test('tell: needed still tells the person when the agent is blocked', async () => {
  const { hub, clock, sent } = setup(
    {
      rules: [
        {
          id: 'daily-digest',
          instruction: 'Digest.',
          match: { source: 'cron', job: 'daily-digest' },
          owner: 'me',
          mode: 'auto',
          tell: 'needed',
        },
      ],
    },
    new ScriptedAgent(() => [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'blocked', summary: 'The feed needs a login' },
    ]),
  )
  await hub.drain()
  clock.now += HOUR
  await hub.drain()

  assert.match(sent().join('\n'), /The feed needs a login/)
  await hub.close()
})

test('a long_lived rule keeps one ticket for the job: later runs carry on in its session, and it stays open', async () => {
  const { hub, clock, agent, sent } = setup({
    cron: [{ job: 'daily-digest', every_ms: HOUR }],
    rules: [
      {
        id: 'daily-digest',
        instruction: 'Digest.',
        match: { source: 'cron', job: 'daily-digest' },
        owner: 'me',
        mode: 'auto',
        ticket: 'long_lived',
      },
    ],
  })
  await hub.drain()
  clock.now += HOUR
  await hub.drain()
  clock.now += HOUR
  await hub.drain()

  assert.equal(hub.tickets().length, 1)
  const [ticket] = hub.tickets()
  assert.equal(ticket.phase, 'idle')
  assert.equal(agent.starts.length, 2)
  assert.equal(agent.starts[1].resumeRef, agent.starts[0].resumeRef ?? 'sess-1')
  assert.match(agent.starts[1].prompt, /superagent:\/\/cron\/daily-digest/)
  assert.equal(sent().length, 2, 'each run still delivers its result')
  assert.equal(hub.status().items.filter((i) => i.kind === 'ticket_needs_person').length, 0)
  await hub.close()
})

test('a job shorter than a minute fires at every slot', async () => {
  const { hub, clock, agent } = setup({ cron: [{ job: 'daily-digest', every_ms: 2000 }] })
  await hub.drain()
  for (let i = 0; i < 3; i++) {
    clock.now += 2000
    await hub.drain()
  }
  assert.equal(agent.starts.length, 3)
  await hub.close()
})

test('tell: needed still answers a person who wrote to the ticket', async () => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'Used the tech feed' },
        ]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'waiting', summary: 'Which feed?' },
        ],
  )
  const { hub, clock, sent } = setup(
    {
      rules: [
        {
          id: 'daily-digest',
          instruction: 'Digest.',
          match: { source: 'cron', job: 'daily-digest' },
          owner: 'me',
          mode: 'auto',
          tell: 'needed',
        },
      ],
    },
    agent,
  )
  await hub.drain()
  clock.now += HOUR
  await hub.drain()
  const thread = `cli:cron:daily-digest:${new Date(START + HOUR / 2).toISOString().slice(0, 19)}`
  hub.receive({
    source: 'cli',
    kind: 'reply',
    requestId: 'q1',
    login: 'me',
    text: 'the tech one',
    thread,
  } as never)
  await hub.drain()

  assert.deepEqual(sent(), ['Which feed?', 'Used the tech feed'])
  await hub.close()
})

test('tell: needed answers a message that arrived while the previous run was still going', async () => {
  let release!: () => void
  const held = new Promise<void>((r) => (release = r))
  let n = 0
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'x' },
    { type: 'report', status: 'ready', summary: `run ${++n}` },
  ])
  const scripted = agent.events.bind(agent)
  agent.events = async function* (h) {
    if (agent.starts.length === 2) await held
    for await (const e of scripted(h)) yield e
  }
  const { hub, clock, sent } = setup(
    {
      cron: [{ job: 'daily-digest', every_ms: HOUR }],
      rules: [
        {
          id: 'daily-digest',
          instruction: 'Digest.',
          match: { source: 'cron', job: 'daily-digest' },
          owner: 'me',
          mode: 'auto',
          tell: 'needed',
          ticket: 'long_lived',
        },
      ],
    },
    agent,
  )
  await hub.drain()
  clock.now += HOUR
  await hub.drain()
  const thread = `cli:cron:daily-digest:${new Date(Math.floor((START + HOUR) / HOUR) * HOUR).toISOString().slice(0, 19)}`
  hub.receive({
    source: 'cli',
    kind: 'reply',
    requestId: 'm1',
    login: 'me',
    text: 'first question',
    thread,
  } as never)
  await hub.drain({ untilRunning: true })
  hub.receive({
    source: 'cli',
    kind: 'reply',
    requestId: 'm2',
    login: 'me',
    text: 'second question',
    thread,
  } as never)
  release()
  await hub.drain()

  assert.deepEqual(sent(), ['run 2', 'run 3'])
  await hub.close()
})

test('E7 Cron: 5-field expression parser, weekdays, timezone, previewNextRuns, disabled jobs, hot-save, run-now, and YAML round-trip', async () => {
  // 1) 5-field cron expression parsing and validation.
  const parsed = parseCronExpression('0,30 9-11 * * 1-5')
  assert.deepEqual(
    [...parsed.minutes].sort((a, b) => a - b),
    [0, 30],
  )
  assert.deepEqual(
    [...parsed.hours].sort((a, b) => a - b),
    [9, 10, 11],
  )
  assert.deepEqual(
    [...parsed.dows].sort((a, b) => a - b),
    [1, 2, 3, 4, 5],
  )
  assert.throws(() => parseCronExpression('* * * *'), /5 fields/)
  assert.throws(() => parseCronExpression('60 * * * *'), /out of bounds/)
  assert.throws(() => validateCronJob({ job: 'bad name', at: ['09:00'] }), /needs a name/)
  assert.throws(
    () => validateCronJob({ job: 'bad-tz', at: ['09:00'], timezone: 'Mars/Olympus' }),
    /timezone is invalid/,
  )

  // 2) previewNextRuns with UTC timezone + 5-field weekday cron.
  // 2026-11-06 is Friday 08:30 UTC -> next 3 runs of "0 9 * * 1-5" in UTC: Fri 09:00, Mon 09:00, Tue 09:00.
  const friMorningUtc = Date.UTC(2026, 10, 6, 8, 30, 0)
  const exprRuns = previewNextRuns(
    { job: 'weekday-9am', cron: '0 9 * * 1-5', timezone: 'UTC' },
    friMorningUtc,
    3,
  )
  assert.deepEqual(exprRuns, [
    Date.UTC(2026, 10, 6, 9, 0, 0),
    Date.UTC(2026, 10, 9, 9, 0, 0),
    Date.UTC(2026, 10, 10, 9, 0, 0),
  ])

  // 3) previewNextRuns with weekdays filter on `at` + disabled job returns [].
  const weeklyRuns = previewNextRuns(
    { job: 'mon-wed', at: ['10:00'], weekdays: [1, 3], timezone: 'UTC' },
    friMorningUtc,
    2,
  )
  assert.deepEqual(weeklyRuns, [
    Date.UTC(2026, 10, 9, 10, 0, 0), // Mon
    Date.UTC(2026, 10, 11, 10, 0, 0), // Wed
  ])
  assert.deepEqual(
    previewNextRuns({ job: 'paused', enabled: false, at: ['10:00'] }, friMorningUtc, 5),
    [],
  )

  // 4) YAML persistence round-trip.
  const cronYamlPath = join(tempDbPath() + '.cron-dir', 'cron.yaml')
  const persistedJobs: CronJob[] = [
    {
      job: 'weekly-audit',
      enabled: true,
      prompt: 'Audit dependencies',
      ticketMode: 'long_lived',
      at: ['09:30'],
      weekdays: [1, 5],
      timezone: 'UTC',
    },
    {
      job: 'custom-expr',
      enabled: false,
      prompt: 'Run nightly checks',
      cron: '15 2 * * *',
      timezone: 'Asia/Shanghai',
    },
  ]
  saveCronJobs(cronYamlPath, persistedJobs)
  assert.deepEqual(loadCronJobs(cronYamlPath), persistedJobs)

  // 5) Hub hot-update saveCronJob / deleteCronJob / runCronJobNow + synthesized rule + disabled skip.
  const savedSnapshots: CronJob[][] = []
  const { hub, clock, agent } = setup({
    cron: [{ job: 'paused-job', enabled: false, prompt: 'Should not auto fire', at: ['08:00'] }],
    rules: [],
    onCronChanged: (next) => savedSnapshots.push(next),
  })
  await hub.drain()
  clock.now += HOUR
  await hub.drain()
  assert.equal(hub.tickets().length, 0, 'disabled job must not auto-fire')

  // Save a new job with prompt -> synthesizes an auto rule and persists via onCronChanged.
  const afterSave = hub.saveCronJob('me', {
    job: 'auto-summary',
    enabled: true,
    prompt: 'Summarize recent commits',
    every_ms: HOUR,
  })
  assert.equal(afterSave.length, 2)
  assert.equal(savedSnapshots.length, 1)
  assert.equal(afterSave.find((j) => j.job === 'auto-summary')?.nextRuns.length, 5)

  // Manual trigger via runCronJobNow runs immediately even before next scheduled slot.
  const triggered = hub.runCronJobNow('me', 'auto-summary')
  assert.match(triggered.triggerId, /^cron:auto-summary:manual:/)
  await hub.drain()
  assert.equal(hub.tickets().length, 1)
  assert.equal(agent.starts.length, 1)
  assert.match(agent.starts[0].prompt, /Summarize recent commits/)
  const statusList = hub.cronJobs()
  const summaryView = statusList.find((j) => j.job === 'auto-summary')
  assert.ok(summaryView?.lastRunAt)
  assert.equal(summaryView?.lastTicketId, hub.tickets()[0].id)

  // Delete job removes it and persists.
  const afterDelete = hub.deleteCronJob('me', 'paused-job')
  assert.deepEqual(
    afterDelete.map((j) => j.job),
    ['auto-summary'],
  )
  await hub.close()
})

test('renaming a project that owns cron jobs cascades project metadata and emits cron change', async () => {
  const savedSnapshots: CronJob[][] = []
  const { hub } = setup({
    projects: [
      { id: 'prj_alpha', name: 'alpha', kind: 'local', path: '/tmp/alpha' },
      { id: 'prj_beta', name: 'beta', kind: 'local', path: '/tmp/beta' },
    ],
    cron: [
      {
        job: 'alpha-nightly',
        enabled: true,
        project: 'alpha',
        prompt: 'Check alpha repo',
        at: ['02:00'],
      },
    ],
    rules: [],
    onCronChanged: (next) => savedSnapshots.push(next),
  })

  const changes: string[] = []
  const unsub = hub.apiDeps.subscribeChanges!((ev: { kind: string }) => {
    changes.push(ev.kind)
  })

  try {
    // Renaming a project with an owned cron job cascades into cronList and emits 'cron'.
    hub.setProjects(
      'me',
      [
        { id: 'prj_alpha', name: 'alpha-v2', kind: 'local', path: '/tmp/alpha-v2' },
        { id: 'prj_beta', name: 'beta', kind: 'local', path: '/tmp/beta' },
      ],
      { renamed: { from: 'alpha', to: 'alpha-v2' } },
    )
    await Promise.resolve()

    assert.equal(savedSnapshots.length, 1)
    assert.equal(savedSnapshots[0][0].project, 'alpha-v2')
    assert.equal(savedSnapshots[0][0].projectId, 'prj_alpha')
    assert.equal(hub.cronJobs().find((j) => j.job === 'alpha-nightly')?.project, 'alpha-v2')
    assert.ok(
      changes.includes('cron'),
      `expected 'cron' change event, got ${JSON.stringify(changes)}`,
    )
    assert.ok(
      changes.includes('projects'),
      `expected 'projects' change event, got ${JSON.stringify(changes)}`,
    )

    // Renaming a project with no owned cron jobs emits 'projects' without 'cron'.
    changes.length = 0
    hub.setProjects(
      'me',
      [
        { id: 'prj_alpha', name: 'alpha-v2', kind: 'local', path: '/tmp/alpha-v2' },
        { id: 'prj_beta', name: 'beta-v2', kind: 'local', path: '/tmp/beta-v2' },
      ],
      { renamed: { from: 'beta', to: 'beta-v2' } },
    )
    await Promise.resolve()

    assert.equal(savedSnapshots.length, 1)
    assert.ok(changes.includes('projects'))
    assert.equal(changes.includes('cron'), false)
  } finally {
    unsub()
    await hub.close()
  }
})
