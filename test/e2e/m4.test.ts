// M4 acceptance (ARCHITECTURE §14), without a chat Source yet (§14.3): a scheduled job runs under
// a Policy rule and delivers to the CLI inbox, and a reply there makes the agent carry on.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  agentCalls,
  argOf,
  hubUp,
  machine,
  planAgent,
  sa,
  scriptedClaude,
  ticketIn,
  waitFor,
} from '../support/e2e.ts'

const RULES = `
- id: daily-digest
  instruction: Pick five articles from my feeds and summarise them.
  match: { source: cron, job: daily-digest }
  mode: auto
`

test(
  'M4: a scheduled digest runs under its rule, and replying to it carries the work on in its session',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    // The job keeps firing while the test runs; each digest run and the follow-up get their own step.
    planAgent(m, [
      {
        when: 'new message',
        report: { status: 'ready', summary: 'Expanded the third article into a short brief' },
      },
      {
        when: 'started by rule',
        report: {
          status: 'ready',
          summary: 'Five articles',
          deliverable: {
            title: 'Five articles worth reading today',
            body: '3. Why queues stall',
            links: ['https://example.com/queues'],
          },
        },
      },
    ])
    const hub = await hubUp(m, {
      hubYaml: ['rules: rules.yaml', 'cron:', '  - { job: daily-digest, every_ms: 2000 }'].join(
        '\n',
      ),
      files: { 'rules.yaml': RULES },
    })

    let ticket = ''
    await waitFor(
      async () => {
        ticket = /(T-[0-9a-f]{8})\s+ended/.exec((await sa(['tickets'], m.env)).out)?.[1] ?? ''
        return !!ticket && /Five articles/.test((await sa(['messages', ticket], m.env)).out)
      },
      () => `the first digest:\n${hub.log()}`,
      10_000,
    )
    const digest = await sa(['messages', ticket], m.env)
    const replied = await sa(
      ['reply', ticket, 'expand the third one', '--wait', '--timeout', '15'],
      m.env,
    )

    assert.match(
      digest.out,
      /Five articles worth reading today[\s\S]*Why queues stall[\s\S]*https:\/\/example\.com\/queues/,
    )
    assert.doesNotMatch(digest.out, /On it/)
    assert.equal(replied.code, 0, replied.out + replied.err + hub.log())
    assert.match(replied.out, /Expanded the third article/)
    const [first, ...rest] = agentCalls(m)
    assert.match(argOf(first.argv, '-p')!, /started by rule daily-digest: Pick five articles/)
    assert.ok(
      rest.some((c) => argOf(c.argv, '--resume') === argOf(first.argv, '--session-id')),
      'the reply resumes the digest session',
    )
    assert.match(
      (await sa(['trace', ticket], m.env)).out,
      /eval\.decided\s+decision=accept\s+strength=inferred[\s\S]*ticket\.created\s+initiator=me\s+rule=daily-digest/,
    )
  },
)

test(
  'M4: agents asking agents for work stop at a chain of 3; the fourth request is refused and the asker told',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      {
        report: {
          status: 'ready',
          summary: 'did my part',
          emit: [{ key: 'next', topic: 'relay', text: 'carry on' }],
        },
      },
    ])
    const hub = await hubUp(m, {
      hubYaml: 'rules: rules.yaml',
      files: {
        'rules.yaml':
          '- { id: relay, instruction: Do the next part of the relay., match: { source: internal, topic: relay }, mode: auto }\n',
      },
    })

    const asked = await sa(['ask', 'start the relay', '--wait', '--timeout', '15'], m.env)
    const first = ticketIn(asked.out)!
    await waitFor(
      async () => /would be request 4/.test((await sa(['messages', first], m.env)).out),
      () => `the refusal:\n${hub.log()}`,
      15_000,
    )

    assert.equal(agentCalls(m).length, 4, 'the asked ticket and three relayed ones')
    const tickets = (await sa(['tickets'], m.env)).out.match(/T-[0-9a-f]{8}/g)!
    const refused = await Promise.all(
      tickets.map((id) => sa(['why', `internal:${id}:next`], m.env)),
    )
    assert.equal(refused.filter((r) => /not_admitted\s+reason=depth/.test(r.out)).length, 1)
  },
)

const ruleFor = (over: string) =>
  `- { id: digest, instruction: Write the digest., match: { source: cron, job: digest }, ${over} }\n`
const every = (ms: number) =>
  ['rules: rules.yaml', 'cron:', `  - { job: digest, every_ms: ${ms} }`].join('\n')

test(
  'M4: a rule in observe mode records that it would accept, and starts nothing',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'never' } }])
    const hub = await hubUp(m, {
      hubYaml: every(1000),
      files: { 'rules.yaml': ruleFor('mode: observe') },
    })

    await waitFor(
      () => /"note":"would_accept"/.test(hub.log()),
      () => `an observed decision:\n${hub.log()}`,
      10_000,
    )

    assert.doesNotMatch((await sa(['tickets'], m.env)).out, /T-/)
    assert.equal(agentCalls(m).length, 0)
    assert.match(
      hub.log(),
      /"kind":"eval.decided"[^\n]*"decision":"ignore"[^\n]*"strength":"inferred"/,
    )
  },
)

test(
  'M4: tell: needed keeps a finished run quiet but tells the owner when the agent is blocked',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { report: { status: 'ready', summary: 'nothing worth saying' } },
      { report: { status: 'blocked', summary: 'The feed needs a login' } },
    ])
    const hub = await hubUp(m, {
      hubYaml: every(1500),
      files: { 'rules.yaml': ruleFor('mode: auto, tell: needed') },
    })

    let blocked = ''
    await waitFor(
      async () => {
        blocked =
          /(T-[0-9a-f]{8})\s+person\/blocked/.exec((await sa(['tickets'], m.env)).out)?.[1] ?? ''
        return !!blocked
      },
      () => `a blocked run:\n${hub.log()}`,
      15_000,
    )
    const quiet = /(T-[0-9a-f]{8})\s+ended/.exec((await sa(['tickets'], m.env)).out)![1]

    // The outbox delivers shortly after the phase changes.
    await waitFor(
      async () => /The feed needs a login/.test((await sa(['messages', blocked], m.env)).out),
      () => `the blocked message:\n${hub.log()}`,
    )
    assert.equal((await sa(['messages', quiet], m.env)).out.trim(), '')
  },
)

test(
  'M4: an agent that sets a reminder is woken in its own session when it is due',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { when: 'superagent://reminder', report: { status: 'ready', summary: 'CI is green; done' } },
      {
        report: {
          status: 'waiting',
          summary: 'waiting for CI',
          later: { key: 'ci', after_seconds: 1, about: 'check CI' },
        },
      },
    ])
    const hub = await hubUp(m)

    const asked = await sa(['ask', 'ship it once CI passes', '--wait', '--timeout', '15'], m.env)
    const ticket = ticketIn(asked.out)!
    await waitFor(
      async () => /CI is green/.test((await sa(['messages', ticket], m.env)).out),
      () => `the reminder run:\n${hub.log()}`,
      15_000,
    )

    assert.match(asked.out, /waiting for CI/)
    const [first, second] = agentCalls(m)
    assert.equal(argOf(second.argv, '--resume'), argOf(first.argv, '--session-id'))
    assert.match((await sa(['tickets'], m.env)).out, new RegExp(`${ticket}\\s+ended`))
  },
)

test(
  'M4: a long_lived rule keeps one ticket for the job and carries each run on in its session',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'today’s digest' } }])
    const hub = await hubUp(m, {
      hubYaml: every(1500),
      files: { 'rules.yaml': ruleFor('mode: auto, ticket: long_lived') },
    })

    await waitFor(
      () => agentCalls(m).length >= 3,
      () => `three runs:\n${hub.log()}`,
      15_000,
    )

    const tickets = (await sa(['tickets'], m.env)).out.match(/T-[0-9a-f]{8}/g) ?? []
    assert.equal(new Set(tickets).size, 1)
    const [first, ...later] = agentCalls(m)
    for (const run of later)
      assert.equal(argOf(run.argv, '--resume'), argOf(first.argv, '--session-id'))
    assert.match((await sa(['tickets'], m.env)).out, /T-[0-9a-f]{8}\s+(idle|working)/)
  },
)

test(
  'M4: decision_log records human rulings via CLI and injects them into context.json, and local skills load',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'Release plan drafted' } }])

    const localSkillDir = join(m.root, 'local-skills', 'corp-release')
    mkdirSync(localSkillDir, { recursive: true })
    writeFileSync(
      join(localSkillDir, 'SKILL.md'),
      '---\nname: corp-release\ndescription: internal release steps\n---\n\nAlways tag release with v-internal.\n',
    )

    const hub = await hubUp(m, {
      files: {
        'workers.yaml': [
          'workspace: { root: work }',
          'skills:',
          `  local: [{ path: ${join(m.root, 'local-skills')}, bind: always, report: name_and_hash }]`,
          'profiles:',
          `  - { id: claude, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], capabilities: [tools:write], bin: ${join(m.root, 'bin', 'claude')} }`,
        ].join('\n'),
      },
    })

    // Record a standing ruling in `decision_log`.
    const decided = await sa(
      ['decide', 'db-choice', 'Use SQLite for single-node deployments.', '--kind', 'decided'],
      m.env,
    )
    assert.equal(decided.code, 0, decided.err)
    assert.match(decided.out, /D-1\s+decided\s+db-choice/)
    const listed = await sa(['decisions'], m.env)
    assert.match(listed.out, /Use SQLite for single-node deployments\./)

    // Start a ticket: it runs locally, receives the local skill and the decision_log ruling in context.json.
    const asked = await sa(['ask', 'prepare the release', '--wait', '--timeout', '20'], m.env)
    assert.equal(asked.code, 0, asked.out + asked.err + hub.log())
    const [firstRun] = agentCalls(m)
    assert.match(
      Object.entries(firstRun.skills)
        .map(([k, v]) => `${k}: ${v}`)
        .join('\n'),
      /local-skills-corp-release: [\s\S]*Always tag release with v-internal\./,
    )

    const addDir = argOf(firstRun.argv, '--add-dir')!
    const contextJson = readFileSync(join(addDir, 'context.json'), 'utf8')
    assert.match(contextJson, /Use SQLite for single-node deployments\./)
  },
)
