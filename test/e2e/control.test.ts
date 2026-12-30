// A person steps in: closing a ticket stops its agent and ends it; reopening carries on in the
// same session.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  E2E,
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

const alive = (pid: number) => {
  try {
    process.kill(pid, 0)
    return true
  } catch {
    return false
  }
}

test(
  'close stops a running agent, ends the ticket and tells the asker; only the asker or an admin may',
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ hang: true }])
    const hub = await hubUp(m)
    const added = await sa(['user', 'add', 'bob'], m.env)
    const bob = {
      ...m.env,
      SA_HUB: /--hub (\S+)/.exec(added.out)![1],
      SA_TOKEN: /--token (\S+)/.exec(added.out)![1],
    }
    await sa(['ask', 'write hello.py'], m.env)
    const pidFile = join(m.root, 'agent-hanging.pid')
    await waitFor(
      () => existsSync(pidFile) && Number(readFileSync(pidFile, 'utf8')) > 0,
      () => `agent to start:\n${hub.log()}`,
    )
    const pid = Number(readFileSync(pidFile, 'utf8'))
    const ticket = ticketIn((await sa(['tickets'], m.env)).out)!

    const refused = await sa(['close', ticket, '--yes'], bob)
    const closed = await sa(['close', ticket, '--yes', '--reason', 'not needed any more'], m.env)

    assert.equal(refused.code, 1)
    assert.match(refused.err, /only the person who asked or an admin/)
    assert.equal(closed.code, 0, closed.err + hub.log())
    assert.match(closed.out, new RegExp(`${ticket}\\s+closed`))
    await waitFor(
      () => !alive(pid),
      () => `agent ${pid} to stop:\n${hub.log()}`,
    )
    assert.match(
      (await sa(['tickets'], m.env)).out,
      new RegExp(`${ticket}\\s+ended\\s+ended=closed`),
    )
    assert.match((await sa(['messages', ticket], m.env)).out, /closed by me: not needed any more/)
    assert.match((await sa(['trace', ticket], m.env)).out, /ticket\.closed\s+by=me/)
    assert.equal((await sa(['close', ticket], m.env)).code, 1)
    assert.equal(agentCalls(m).length, 1)
  },
)

test(
  'reopen carries an ended ticket on in its own session with the new instructions',
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { report: { status: 'ready', summary: 'Wrote hello.py' } },
      { report: { status: 'ready', summary: 'Added a test too' } },
    ])
    const hub = await hubUp(m)
    const added = await sa(['user', 'add', 'bob'], m.env)
    const bob = {
      ...m.env,
      SA_HUB: /--hub (\S+)/.exec(added.out)![1],
      SA_TOKEN: /--token (\S+)/.exec(added.out)![1],
    }
    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '15'], m.env)
    const ticket = ticketIn(asked.out)!
    assert.match(asked.out, /\bended\b/)

    const refused = await sa(['reopen', ticket, 'add a test'], bob)
    const refusedReply = await sa(['reply', ticket, 'add a test'], bob)
    assert.equal(refusedReply.code, 1)
    assert.match(refusedReply.err, /only the person who asked or an admin/)
    const empty = await sa(['reopen', ticket, ' '], m.env)
    const reopened = await sa(['reopen', ticket, 'add a test', '--wait', '--timeout', '15'], m.env)

    assert.equal(refused.code, 1)
    assert.match(refused.err, /only the person who asked or an admin/)
    assert.equal(empty.code, 1)
    assert.equal(reopened.code, 0, reopened.out + reopened.err + hub.log())
    assert.match(reopened.out, /Added a test too[\s\S]*\bended\b/)
    const [first, second] = agentCalls(m)
    assert.equal(argOf(second.argv, '--resume'), argOf(first.argv, '--session-id'))
    assert.match((await sa(['trace', ticket], m.env)).out, /ticket\.reopened\s+by=me/)
    assert.equal((await sa(['reopen', ticket.replace(/.$/, 'x'), 'hi'], m.env)).code, 1)
  },
)

test('reopen refuses a ticket that is still open', E2E, async (t) => {
  const m = machine(t, { claude: scriptedClaude })
  planAgent(m, [{ report: { status: 'waiting', summary: 'Python 2 or 3?' } }])
  await hubUp(m)
  const ticket = ticketIn(
    (await sa(['ask', 'write hello.py', '--wait', '--timeout', '15'], m.env)).out,
  )!

  const r = await sa(['reopen', ticket, 'go on'], m.env)

  assert.equal(r.code, 1)
  assert.match(r.err, /still open; use superagent reply/)
})

test(
  'archive and unarchive transition ended tickets via CLI and reply reopens archived tickets',
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { report: { status: 'ready', summary: 'Initial script ready' } },
      { report: { status: 'ready', summary: 'Continued after archive' } },
    ])
    const hub = await hubUp(m)
    const asked = await sa(['ask', 'write hello.py', '--wait', '--timeout', '15'], m.env)
    const ticket = ticketIn(asked.out)!
    assert.match(asked.out, /\bended\b/)

    const archived = await sa(['archive', ticket, '--reason', 'done'], m.env)
    assert.equal(archived.code, 0, archived.err + hub.log())
    assert.match(archived.out, new RegExp(`${ticket}\\s+archived`))
    assert.doesNotMatch((await sa(['tickets'], m.env)).out, new RegExp(ticket))
    assert.match(
      (await sa(['tickets', '--all'], m.env)).out,
      new RegExp(`${ticket}\\s+archived\\s+ended=ready\\s+archived=done`),
    )

    const unarchived = await sa(['unarchive', ticket], m.env)
    assert.equal(unarchived.code, 0, unarchived.err + hub.log())
    assert.match(unarchived.out, new RegExp(`${ticket}\\s+unarchived`))
    assert.match(
      (await sa(['tickets'], m.env)).out,
      new RegExp(`${ticket}\\s+ended\\s+ended=ready`),
    )

    assert.equal((await sa(['archive', ticket], m.env)).code, 0)
    const replied = await sa(
      ['reply', ticket, 'one more adjustment', '--wait', '--timeout', '15'],
      m.env,
    )
    assert.equal(replied.code, 0, replied.err + hub.log())
    assert.match(replied.out, /Continued after archive[\s\S]*\bended\b/)
  },
)
