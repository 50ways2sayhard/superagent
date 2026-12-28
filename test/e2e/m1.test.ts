// M1 acceptance (ARCHITECTURE §14), through the CLI channel: work is delivered, answers carry on
// in the same session, a Hub restart does not lose work, and failing agents are retried.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  E2E,
  agentCalls,
  argOf,
  hubUp,
  machine,
  planAgent,
  sa,
  scriptedClaude,
  serve,
  ticketIn,
  waitFor,
} from '../support/e2e.ts'

test("M1: a reply to the agent's question carries on in the same agent session", E2E, async (t) => {
  const m = machine(t, { claude: scriptedClaude })
  planAgent(m, [
    { report: { status: 'waiting', summary: 'Python 2 or 3?' } },
    { report: { status: 'ready', summary: 'Wrote hello.py for Python 3' } },
  ])
  const hub = await hubUp(m)

  const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '15'], m.env)
  const ticket = ticketIn(asked.out)!
  const replied = await sa(['reply', ticket, '3', '--wait', '--timeout', '15'], m.env)

  assert.match(asked.out, /Python 2 or 3\?/, asked.err + hub.log())
  assert.equal(replied.code, 0, replied.err + hub.log())
  assert.match(replied.out, /Wrote hello\.py for Python 3/)
  const [first, second] = agentCalls(m)
  assert.equal(argOf(second.argv, '--resume'), argOf(first.argv, '--session-id'))
})

test(
  'M1: work running when the hub is killed resumes in its session after a restart',
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { hang: true },
      { report: { status: 'ready', summary: 'Finished after the restart' } },
    ])
    const first = await hubUp(m)

    await sa(['ask', 'write hello.py'], m.env)
    await waitFor(
      async () => / working/.test((await sa(['tickets'], m.env)).out),
      () => `agent to start:\n${first.log()}`,
    )
    const ticket = ticketIn((await sa(['tickets'], m.env)).out)!
    await first.kill('SIGKILL')
    const second = await serve(m)

    await waitFor(
      async () => /Finished after the restart/.test((await sa(['messages', ticket], m.env)).out),
      () => `delivery after restart:\n${second.log()}`,
    )
    const [before, after] = agentCalls(m)
    assert.equal(argOf(after.argv, '--resume'), argOf(before.argv, '--session-id'))
    assert.match(argOf(after.argv, '-p')!, /hub restarted/)
    assert.match((await sa(['trace', ticket], m.env)).out, /assignment\.recovered\s+resume=true/)
  },
)

test('M1: three failed runs tell the asker, and the fourth delivers', E2E, async (t) => {
  const m = machine(t, { claude: scriptedClaude })
  planAgent(m, [
    { fail: 'boom 1' },
    { fail: 'boom 2' },
    { fail: 'boom 3' },
    { report: { status: 'ready', summary: 'Done on run 4' } },
  ])
  const hub = await hubUp(m)

  const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '15'], m.env)

  assert.equal(asked.code, 0, asked.err + hub.log())
  assert.match(asked.out, /failed 3 times in a row; still retrying\. Last error: boom 3/)
  assert.match(asked.out, /Done on run 4/)
})

test(
  'M1: an agent that keeps failing is given up on after ten runs, and ask exits 1',
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ fail: 'boom' }])
    const hub = await hubUp(m)

    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '20'], m.env)

    assert.equal(asked.code, 1, asked.out + asked.err + hub.log())
    assert.match(asked.out, /Giving up after 10 failed attempts/)
    assert.equal(agentCalls(m).length, 10)
  },
)
