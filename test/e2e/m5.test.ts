// M5 acceptance (ARCHITECTURE §14): operating the Hub — only problems a person must handle are
// shown, and a person can stop the Hub acting without losing what arrives meanwhile.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  agentCalls,
  hubUp,
  machine,
  planAgent,
  sa,
  scriptedClaude,
  ticketIn,
  waitFor,
} from '../support/e2e.ts'

test(
  'M5: a paused hub records new requests but starts nothing until resumed; only an admin can pause',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'Wrote hello.py' } }])
    const hub = await hubUp(m)
    const added = await sa(['user', 'add', 'bob'], m.env)
    const bob = {
      ...m.env,
      SA_HUB: /--hub (\S+)/.exec(added.out)![1],
      SA_TOKEN: /--token (\S+)/.exec(added.out)![1],
    }

    const refused = await sa(['pause', '--yes'], bob)
    const paused = await sa(['pause', '--yes', '--reason', 'upgrading the runner'], m.env)
    const asked = await sa(['ask', 'write hello.py'], m.env)
    await new Promise((r) => setTimeout(r, 2500))
    const whilePaused = await sa(['status'], m.env)
    const callsWhilePaused = agentCalls(m).length
    const resumed = await sa(['resume'], m.env)
    const ticket = ticketIn((await sa(['tickets'], m.env)).out) ?? ticketIn(asked.out)
    await waitFor(
      async () => /Wrote hello\.py/.test((await sa(['messages', ticket ?? ''], m.env)).out),
      () => `work after resume:\n${hub.log()}`,
    )

    assert.equal(refused.code, 1)
    assert.match(refused.err, /admin only/)
    assert.equal(paused.code, 0, paused.err)
    assert.equal(asked.code, 0, asked.err)
    assert.equal(callsWhilePaused, 0)
    assert.match(whilePaused.out, /hub_paused\s+by=me\s+reason=upgrading the runner/)
    assert.equal(resumed.code, 0)
    assert.equal(agentCalls(m).length, 1)
    assert.match((await sa(['status'], m.env)).out, /^status: ok \(0\)\n$/)
    assert.match((await sa(['tickets'], m.env)).out, new RegExp(`${ticket}\\s+ended`))
  },
)

test(
  'M5: usage and metrics report token spend, feedback labels decisions, and replay catches policy regressions',
  { timeout: 60_000 },
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { report: { status: 'ready', summary: 'Digest done' }, when: 'rule digest' },
      { report: { status: 'ready', summary: 'Noisy done' }, when: 'rule noisy' },
    ])
    writeFileSync(
      join(m.root, 'rules.yaml'),
      [
        '- { id: digest, instruction: Summarize, match: { source: cron, job: digest }, mode: auto }',
        '- { id: noisy, instruction: Triage, match: { source: cron, job: noisy }, mode: auto }',
      ].join('\n'),
    )
    const hub = await hubUp(m, {
      hubYaml: [
        'rules: ' + join(m.root, 'rules.yaml'),
        'cron:',
        '  - { job: digest, every_ms: 500 }',
        '  - { job: noisy, every_ms: 500 }',
      ].join('\n'),
    })

    await waitFor(
      async () => agentCalls(m).length >= 2,
      () => `both cron rules to run:\n${hub.log()}`,
    )
    await sa(['pause', '--yes'], m.env)

    const u = await sa(['usage'], m.env)
    assert.equal(u.code, 0, u.err)
    assert.match(
      u.out,
      /^total\s+runs=[2-9]\d*\s+duration=\S+\s+in=[2-9]\d*\s+out=[2-9]\d*\s+costUsd=0/m,
    )

    const met = await sa(['metrics'], m.env)
    assert.equal(met.code, 0, met.err)
    assert.match(met.out, /tickets\s+total=[2-9]/)

    // Label one digest ticket `correct` and one noisy ticket `false_wake`.
    const ticketsOut = (await sa(['tickets', '--json'], m.env)).out
    const tickets = JSON.parse(ticketsOut) as { id: string }[]
    let digestTicket = ''
    let noisyTicket = ''
    for (const tk of tickets) {
      const tr = (await sa(['trace', tk.id], m.env)).out
      if (/rule=digest/.test(tr) && !digestTicket) digestTicket = tk.id
      if (/rule=noisy/.test(tr) && !noisyTicket) noisyTicket = tk.id
    }
    assert.ok(
      digestTicket && noisyTicket,
      `expected both digest and noisy tickets in ${ticketsOut}`,
    )

    assert.equal((await sa(['feedback', digestTicket, 'correct'], m.env)).code, 0)
    assert.equal(
      (await sa(['feedback', noisyTicket, 'false_wake', '--reason', 'chatty'], m.env)).code,
      0,
    )

    // Candidate policy 1: turn off noisy -> fixes false_wake, exit 0.
    const fixedPolicy = join(m.root, 'policy-fixed.yaml')
    writeFileSync(
      fixedPolicy,
      [
        '- { id: digest, instruction: Summarize, match: { source: cron, job: digest }, mode: auto }',
        '- { id: noisy, instruction: Triage, match: { source: cron, job: noisy }, mode: off }',
      ].join('\n'),
    )
    const okReplay = await sa(['replay', '--policy', fixedPolicy], m.env)
    assert.equal(okReplay.code, 0, okReplay.out + okReplay.err)
    assert.match(okReplay.out, /regressions=0[\s\S]*verdict=fixed_false_wake/)

    // Candidate policy 2: turn off digest too -> regresses `correct` decision, exit 1.
    const badPolicy = join(m.root, 'policy-bad.yaml')
    writeFileSync(
      badPolicy,
      '- { id: digest, instruction: Summarize, match: { source: cron, job: digest }, mode: observe }\n',
    )
    const badReplay = await sa(['replay', '--policy', badPolicy], m.env)
    assert.equal(badReplay.code, 1)
    assert.match(badReplay.out, /verdict=regressed/)
  },
)
