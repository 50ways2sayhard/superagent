// M1.5 acceptance (ARCHITECTURE §14): what happened to a request, and why, is answered by one
// `superagent` command, without reading process logs.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  E2E,
  hubUp,
  machine,
  planAgent,
  sa,
  scriptedClaude,
  ticketIn,
  waitFor,
} from '../support/e2e.ts'

test(
  "M1.5: trace tells a ticket's story, failures included, and run points at what each run left",
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ fail: 'boom 1' }, { report: { status: 'ready', summary: 'Wrote hello.py' } }])
    const hub = await hubUp(m)
    const asked = await sa(
      ['ask', 'write hello.py with the codeword zebra-42', '--wait', '--timeout', '15'],
      m.env,
    )
    const ticket = ticketIn(asked.out)!

    const trace = await sa(['trace', ticket], m.env)

    assert.equal(trace.code, 0, trace.err + hub.log())
    const story = [
      /trigger\.received\s+source=cli\s+kind=message\s+disposition=queued/,
      /eval\.decided\s+decision=accept/,
      /ticket\.created\s+initiator=me/,
      /assignment\.ended\s+outcome=error\s+failure=transient\s+message=boom 1/,
      /retry\.scheduled\s+failure=transient\s+attempt=1/,
      /report\.received\s+status=ready/,
    ]
    let rest = trace.out
    for (const step of story) {
      const at = rest.search(step)
      assert.ok(at >= 0, `trace is missing ${step} (in order):\n${trace.out}`)
      rest = rest.slice(at)
    }
    const [failed, delivered] = [
      ...trace.out.matchAll(/assignment\.created .*assignment=(A-[0-9a-f]{8})/g),
    ].map((x) => x[1])
    const failedRun = await sa(['run', failed], m.env)
    assert.match(
      failedRun.out,
      /outcome=error\s+failure=transient\s+message=boom 1\s+exitCodes=\[1\]/,
    )
    assert.match(failedRun.out, /stderr\.log/)
    const archive = /archive=(\S+)/.exec(failedRun.out)![1]
    assert.match(readFileSync(join(archive, 'stderr.log'), 'utf8'), /boom 1/)
    assert.match((await sa(['run', delivered], m.env)).out, /outcome=turn_end\s+.*usage=/)

    // The Hub's log is one JSON line per journal entry, carrying ids and never the request text.
    const lines = hub
      .log()
      .split('\n')
      .filter((l) => l.startsWith('{'))
    assert.ok(lines.some((l) => JSON.parse(l).ticketId === ticket))
    assert.doesNotMatch(hub.log(), /zebra-42/)
  },
)

test(
  'M1.5: a request turned away tells the asker why and names the trigger an admin can look up',
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [{ report: { status: 'ready', summary: 'never' } }])
    await hubUp(m)
    const added = await sa(['user', 'add', 'bob'], m.env)
    const bob = {
      ...m.env,
      SA_HUB: /--hub (\S+)/.exec(added.out)![1],
      SA_TOKEN: /--token (\S+)/.exec(added.out)![1],
    }

    const asked = await sa(['ask', 'write hello.py'], bob)

    assert.equal(asked.code, 1)
    assert.match(
      asked.err,
      /turned away: not_admitted\s+reason=not_allowlisted\s+trigger=cli:ask:\S+/,
    )
    assert.doesNotMatch((await sa(['tickets'], m.env)).out, /T-/)
    const trigger = /trigger=(\S+)/.exec(asked.err)![1]
    assert.match((await sa(['why', trigger], m.env)).out, /not_admitted\s+reason=not_allowlisted/)
    assert.match(
      (await sa(['trace', trigger], m.env)).out,
      /trigger\.received\s+source=cli\s+kind=message\s+disposition=not_admitted/,
    )
  },
)

test(
  'M1.5: status is 0 and lists work waiting on a person; a silent run makes it exit 2',
  E2E,
  async (t) => {
    const m = machine(t, { claude: scriptedClaude })
    planAgent(m, [
      { report: { status: 'blocked', summary: 'I need write access to the repo' } },
      { hang: true },
    ])
    const hub = await hubUp(m, { timing: { silent_after_ms: 500 } })
    const blocked = ticketIn(
      (await sa(['ask', 'write hello.py', '--wait', '--timeout', '15'], m.env)).out,
    )!

    const healthy = await sa(['status'], m.env)
    await sa(['ask', 'write bye.py'], m.env)
    await waitFor(
      async () => (await sa(['status'], m.env)).code === 2,
      () => `status to flag the silent run:\n${hub.log()}`,
    )
    const silent = await sa(['status'], m.env)

    assert.equal(healthy.code, 0, healthy.out + healthy.err)
    assert.match(
      healthy.out,
      new RegExp(`ticket_needs_person\\s+ticketId=${blocked}\\s+phase=person/blocked`),
    )
    assert.match(silent.out, /status: component errors \(2\)/)
    assert.match(
      silent.out,
      /assignment_silent\s+ticketId=T-[0-9a-f]{8}\s+assignmentId=A-[0-9a-f]{8}/,
    )
  },
)
