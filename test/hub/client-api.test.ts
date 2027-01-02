import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import {
  AcceptAllMainSession,
  FakeGitHub,
  ScriptedAgent,
  issueComment,
  pullClosed,
  tempDbPath,
} from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import { clientHub, type ClientHub } from '../support/client-hub.ts'
import { resolveRequestId } from '../../src/api/routes/types.ts'
import { DEFAULT_SETTINGS, type ProjectConfig, type RoleConfig } from '../../src/config/defaults.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { DatabaseSync } from 'node:sqlite'
import { appendConversation } from '../../src/hub/store/conversation.ts'
import { buildReadOnlyGitArgs } from '../../src/hub/shared/git-diff.ts'
import type {
  AssignmentSpec,
  Executor,
  ExecutorEvents,
  ProfileInfo,
} from '../../src/protocol/assignment.ts'
import type { MainSession, MainSessionModel } from '../../src/hub/session/main-session.ts'

// Follows a ticket through the updates long-poll until it needs a person or ends.
async function follow(h: ClientHub, ref: string, token?: string) {
  let cursor = 0
  const messages: string[] = []
  for (let i = 0; i < 100; i++) {
    const r = await h.call('/api/v1/updates', { ref, after: cursor, waitMs: 2000 }, token)
    assert.equal(r.status, 200)
    messages.push(...r.body.messages.map((m: { body: string }) => m.body))
    cursor = r.body.cursor
    if (r.body.settled) return { ...r.body, messages }
  }
  throw new Error('never settled')
}

test('a task asked over the API runs, and its ack and result come back as messages', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const done = await follow(h, asked.body.triggerId)

  assert.equal(asked.status, 200)
  assert.equal(asked.body.disposition, 'queued')
  assert.match(done.ticketId, /^T-/)
  assert.equal(done.phase, 'ended')
  assert.match(done.messages[0], /On it/)
  assert.match(done.messages.at(-1), /Wrote hello\.py/)
  assert.match(readFileSync(h.agent.starts[0].contextFile, 'utf8'), /write hello\.py/)
})

test('asking again with the same request id does not start a second ticket', async (t) => {
  const h = await clientHub(t)

  const a = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const b = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  await follow(h, a.body.triggerId)

  assert.equal(b.body.disposition, 'duplicate')
  assert.equal(b.body.triggerId, a.body.triggerId)
  assert.equal(h.hub.tickets().length, 1)
})

test('only known users get in, and only allowlisted ones can start work', async (t) => {
  const h = await clientHub(t)

  const anonymous = await h.call('/api/v1/ask', { text: 'hi', requestId: 'r-0' }, null)
  const bob = await h.call('/api/v1/ask', { text: 'rm -rf', requestId: 'r-2' }, h.tokens.bob)
  const why = await h.call('/api/v1/why', { ref: bob.body.triggerId }, h.tokens.bob)

  assert.equal(anonymous.status, 401)
  assert.equal(bob.body.disposition, 'not_admitted')
  assert.deepEqual([why.body.outcome, why.body.reason], ['not_admitted', 'not_allowlisted'])
})

test('a reply continues the same ticket in the same agent session', async (t) => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'Added the test' },
        ]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'waiting', summary: 'Python 2 or 3?' },
        ],
  )
  const h = await clientHub(t, { agent })
  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const first = await follow(h, asked.body.triggerId)
  assert.equal(first.phase, 'person/answer')
  assert.match(first.messages.at(-1), /Python 2 or 3\?/)

  const replied = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: '3, and add a test',
    requestId: 'r-3',
  })
  const second = await follow(h, first.ticketId)

  assert.equal(replied.body.disposition, 'fanned_out')
  assert.equal(agent.starts[1].resumeRef, 'sess-1')
  assert.match(readFileSync(agent.starts[1].contextFile, 'utf8'), /3, and add a test/)
  assert.match(second.messages.at(-1), /Added the test/)
})

test("a ticket's inputs replay the original ask and each reply, oldest first", async (t) => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: 'Added the test' }]
      : [{ type: 'report', status: 'waiting', summary: 'Python 2 or 3?' }],
  )
  const h = await clientHub(t, { agent })
  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const first = await follow(h, asked.body.triggerId)
  await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: '3, and add a test',
    requestId: 'r-2',
  })
  await follow(h, first.ticketId)

  const r = await h.call('/api/v1/messages', { ticketId: first.ticketId })

  assert.equal(r.status, 200)
  assert.deepEqual(
    r.body.inputs.map((i: { text: string }) => i.text),
    ['write hello.py', '3, and add a test'],
  )
  assert.deepEqual(
    r.body.inputs.map((i: { author: string }) => i.author),
    ['alice', 'alice'],
  )
  assert.ok(r.body.inputs[0].at <= r.body.inputs[1].at)
})

test('views and the status are available to any user; admin actions are not', async (t) => {
  const h = await clientHub(t)

  const status = await h.call('/api/v1/status', {}, h.tokens.bob)
  const denied = await h.call('/api/v1/users/add', { login: 'mallory' }, h.tokens.bob)
  const user = await h.call('/api/v1/users/add', { login: 'carol' })

  assert.deepEqual([status.status, status.body.code], [200, 0])
  assert.equal(denied.status, 403)
  assert.match(user.body.token, /^[\w-]{20,}$/)
  assert.equal((await h.call('/api/v1/tickets', {}, user.body.token)).status, 200)
})

test('a reply returns the message cursor from before it was sent, so a fast answer is never skipped', async (t) => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: 'Added the test' }]
      : [{ type: 'report', status: 'waiting', summary: 'Python 2 or 3?' }],
  )
  const h = await clientHub(t, { agent })
  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const first = await follow(h, asked.body.triggerId)

  const replied = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: '3',
    requestId: 'r-2',
  })
  await follow(h, first.ticketId)
  const after = await h.call('/api/v1/updates', {
    ref: first.ticketId,
    after: replied.body.cursor,
    waitMs: 0,
  })

  assert.equal(typeof replied.body.cursor, 'number')
  assert.deepEqual(
    after.body.messages.map((m: { body: string }) => m.body),
    ['Added the test'],
  )
})

test('a task from the command line is worked in place, with no branch or pull request asked for', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  await follow(h, asked.body.triggerId)

  const prompt = h.agent.starts[0].prompt
  assert.doesNotMatch(prompt, /open a pull request when|work on a branch/i)
  assert.match(prompt, /no branch to push or pull request to open/)
  assert.doesNotMatch(prompt, /superagent:\/\//)
  assert.match(prompt, /current directory/i)
})

test('updates say which agent took the ticket', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const done = await follow(h, asked.body.triggerId)

  assert.deepEqual(done.assignee, { agent: 'fake', profile: 'default' })
  const listed = await h.call('/api/v1/tickets', {})
  assert.deepEqual(listed.body.tickets[0].worker, {
    agent: 'fake',
    profile: 'default',
    kind: 'work',
  })
})

test('a GitHub ticket closed by its merged PR can be reopened from the CLI; the work resumes and reports on GitHub', async (t) => {
  const github = new FakeGitHub()
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'Follow-up done',
            pr: 'https://github.com/acme/app/pull/457',
          },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'Fixed',
            pr: 'https://github.com/acme/app/pull/456',
          },
        ],
  )
  const h = await clientHub(t, {
    agent,
    overrides: {
      sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    },
  })
  h.hub.receive(issueComment({ body: '@superagent please fix this', user: 'alice' }))
  await h.hub.drain()
  h.hub.receive(pullClosed({ number: 456, merged: true }))
  await h.hub.drain()
  const ticket = h.hub.tickets()[0]
  assert.equal(ticket.phase, 'ended')

  const r = await h.call('/api/v1/reopen', {
    ticketId: ticket.id,
    text: 'the fix missed the Windows path',
    requestId: 'ro-1',
  })
  await h.hub.drain()

  assert.equal(r.status, 200, JSON.stringify(r.body))
  assert.equal(agent.starts.length, 2)
  assert.equal(agent.starts[1].resumeRef, agent.starts[0].resumeRef ?? 'sess-1')
  assert.ok(
    github.comments.some((c) => /pull\/457/.test(c.body)),
    github.comments.map((c) => c.body).join('\n---\n'),
  )
  assert.ok(!github.comments.some((c) => /undefined/.test(c.body)))
  assert.equal(h.hub.tickets()[0].phase, 'person/review')
})

test('a reopened GitHub ticket whose follow-up opens no new PR is answered directly without a PR review link', async (t) => {
  const github = new FakeGitHub()
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'It was a docs question; answered.' },
        ]
      : [
          { type: 'text', text: 'x' },
          {
            type: 'report',
            status: 'ready',
            summary: 'Fixed',
            pr: 'https://github.com/acme/app/pull/456',
          },
        ],
  )
  const h = await clientHub(t, {
    agent,
    overrides: {
      sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    },
  })
  h.hub.receive(issueComment({ body: '@superagent please fix this', user: 'alice' }))
  await h.hub.drain()
  h.hub.receive(pullClosed({ number: 456, merged: true }))
  await h.hub.drain()
  const ticket = h.hub.tickets()[0].id

  const bad = await h.call('/api/v1/reopen', {
    ticketId: ticket,
    text: 'why?',
    requestId: 'no spaces allowed',
  })
  const r = await h.call('/api/v1/reopen', {
    ticketId: ticket,
    text: 'why does the doc say otherwise?',
    requestId: 'ro-2',
  })
  await h.hub.drain()

  assert.equal(bad.status, 400)
  assert.equal(r.status, 200)
  const last = github.comments.at(-1)!.body
  assert.match(last, /answered/)
  assert.doesNotMatch(last, /Ready for review/)
  assert.equal(h.hub.tickets()[0].phase, 'ended')
})

test('client operations work over WebSocket (/api/v1/ws)', async (t) => {
  const h = await clientHub(t)
  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(h.tokens.alice)}`,
  )
  await new Promise<void>((r, j) => {
    ws.onopen = () => r()
    ws.onerror = j
  })
  t.after(() => ws.close())

  const rpc = (id: string, op: string, body: unknown = {}) =>
    new Promise<any>((resolve) => {
      const onMsg = (ev: MessageEvent) => {
        const msg = JSON.parse(String(ev.data))
        if (msg.id === id) {
          ws.removeEventListener('message', onMsg)
          resolve(msg)
        }
      }
      ws.addEventListener('message', onMsg)
      ws.send(JSON.stringify({ id, op, body }))
    })

  const who = await rpc('1', 'whoami')
  assert.equal(who.ok, true)
  assert.equal(who.data.login, 'alice')

  const asked = await rpc('2', 'ask', { text: 'write hello.py', requestId: 'ws-req-1' })
  assert.equal(asked.ok, true)
  const done = await follow(h, asked.data.triggerId)

  const msgs = await rpc('3', 'messages', { ticketId: done.ticketId })
  assert.equal(msgs.ok, true)
  assert.match(
    msgs.data.messages.map((m: { body: string }) => m.body).join('\n'),
    /Wrote hello\.py/,
  )
})

test('client API answers CORS preflight OPTIONS and includes CORS headers on POST responses', async (t) => {
  const h = await clientHub(t)

  const preflight = await fetch(h.url + '/api/v1/whoami', {
    method: 'OPTIONS',
    headers: {
      origin: 'http://localhost:8080',
      'access-control-request-method': 'POST',
      'access-control-request-headers': 'authorization, content-type',
    },
  })
  assert.equal(preflight.status, 204)
  assert.equal(preflight.headers.get('access-control-allow-origin'), '*')
  assert.match(preflight.headers.get('access-control-allow-methods') ?? '', /POST/)
  assert.match(preflight.headers.get('access-control-allow-headers') ?? '', /authorization/i)

  const post = await fetch(h.url + '/api/v1/whoami', {
    method: 'POST',
    headers: {
      origin: 'http://localhost:8080',
      authorization: `Bearer ${h.tokens.alice}`,
      'content-type': 'application/json',
    },
    body: '{}',
  })
  assert.equal(post.status, 200)
  assert.equal(post.headers.get('access-control-allow-origin'), '*')

  const unauthorized = await fetch(h.url + '/api/v1/whoami', {
    method: 'POST',
    headers: {
      origin: 'http://localhost:8080',
      authorization: 'Bearer bad-token',
      'content-type': 'application/json',
    },
    body: '{}',
  })
  assert.equal(unauthorized.status, 401)
  assert.equal(unauthorized.headers.get('access-control-allow-origin'), '*')
})

test('naming worker derives a readable ticket title and preserves project scope on tickets', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/ask', {
    text: 'Fix macOS localhost sandbox network entitlement',
    scope: 'superagent/gui',
    requestId: 'r-title-1',
  })
  await follow(h, asked.body.triggerId)

  const list = await h.call('/api/v1/tickets', {})
  assert.equal(list.status, 200)
  assert.equal(list.body.tickets.length, 1)
  assert.equal(list.body.tickets[0].title, 'Fix macOS localhost sandbox network entitlement')
  assert.equal(list.body.tickets[0].scope, 'superagent/gui')
})

test("a run's interim steps are replayed by messages and streamed through updates", async (t) => {
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'Let me look at the code' },
    { type: 'tool', name: 'Read' },
    { type: 'tool', name: 'Bash' },
    {
      type: 'text',
      text: 'All set.\n```superagent-report\n{"status":"ready","summary":"Wrote hello.py"}\n```',
    },
    { type: 'report', status: 'ready', summary: 'Wrote hello.py' },
  ])
  const h = await clientHub(t, { agent })

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const done = await follow(h, asked.body.triggerId)

  const convo = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  assert.equal(convo.status, 200)
  assert.deepEqual(
    convo.body.activity.map((a: { kind: string }) => a.kind),
    ['text', 'tool', 'tool', 'text'],
  )
  assert.equal(convo.body.activity[0].text, 'Let me look at the code')
  assert.equal(convo.body.activity[1].text, 'Read')
  // The report envelope is stripped: only the visible part of the last message stays.
  assert.equal(convo.body.activity[3].text, 'All set.')

  const inc = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    activityAfter: 0,
    waitMs: 0,
  })
  assert.equal(inc.body.activity.length, 4)
  assert.equal(inc.body.activityCursor, inc.body.activity.at(-1).id)
  const next = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: inc.body.cursor,
    activityAfter: inc.body.activityCursor,
    waitMs: 0,
  })
  assert.equal(next.body.activity.length, 0)
})
test('explicit progress reports are recorded as activity and streamed via updates', async (t) => {
  const agent = new ScriptedAgent(() => [
    { type: 'tool', name: 'Read' },
    {
      type: 'report',
      status: 'progress',
      summary: 'Checked TabBar controller; patching animation.',
    },
    // Duplicate consecutive progress summary is collapsed; distinct progress appends.
    {
      type: 'report',
      status: 'progress',
      summary: 'Checked TabBar controller; patching animation.',
    },
    { type: 'report', status: 'progress', summary: 'Running widget tests now.' },
    { type: 'report', status: 'ready', summary: 'Animation updated.' },
  ])
  const h = await clientHub(t, { agent })

  const asked = await h.call('/api/v1/ask', { text: 'polish animation', requestId: 'r-prog-1' })
  const done = await follow(h, asked.body.triggerId)

  const convo = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  assert.equal(convo.status, 200)
  assert.deepEqual(
    convo.body.activity.map((a: { kind: string; text: string }) => [a.kind, a.text]),
    [
      ['tool', 'Read'],
      ['text', 'Checked TabBar controller; patching animation.'],
      ['text', 'Running widget tests now.'],
    ],
  )

  const inc = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    activityAfter: 0,
    waitMs: 0,
  })
  assert.equal(inc.body.activity.length, 3)
  assert.equal(inc.body.activity[1].text, 'Checked TabBar controller; patching animation.')
})

test('updates without activityAfter are not woken by run activity', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  await follow(h, asked.body.triggerId)
  const u = await h.call('/api/v1/updates', {
    ref: (await h.call('/api/v1/tickets', {})).body.tickets[0].id,
    after: 0,
    waitMs: 0,
  })

  assert.deepEqual(u.body.activity, [])
  assert.equal(u.body.activityCursor, undefined)
})

test('updates returns inputs only when includeInputs is true', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-inc-1' })
  const done = await follow(h, asked.body.triggerId)

  const convo = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  assert.equal(convo.status, 200)
  assert.ok(Array.isArray(convo.body.inputs) && convo.body.inputs.length >= 1)

  const withoutInputs = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    waitMs: 0,
  })
  assert.equal(withoutInputs.status, 200)
  assert.equal('inputs' in withoutInputs.body, false)

  const withFalse = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    waitMs: 0,
    includeInputs: false,
  })
  assert.equal(withFalse.status, 200)
  assert.equal('inputs' in withFalse.body, false)

  const withInputs = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    waitMs: 0,
    includeInputs: true,
  })
  assert.equal(withInputs.status, 200)
  assert.deepEqual(withInputs.body.inputs, convo.body.inputs)
  assert.equal(withInputs.body.ticketId, done.ticketId)
  assert.ok(Array.isArray(withInputs.body.messages))
})

test('updates supports includeMessages=false, inputsAfter cursoring, and messages returns assignee', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/instruct', {
    text: 'initial prompt with screenshot',
    requestId: 'r-cur-0',
    images: [{ data: PNG_1PX, mimeType: 'image/png' }],
  })
  assert.equal(asked.status, 200)
  const done = await follow(h, asked.body.triggerId)

  // messages RPC includes assignee alongside messages, inputs, and activity.
  const convo = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  assert.equal(convo.status, 200)
  assert.ok(convo.body.assignee && typeof convo.body.assignee === 'object')
  assert.ok(Array.isArray(convo.body.messages) && convo.body.messages.length >= 1)
  assert.ok(Array.isArray(convo.body.inputs) && convo.body.inputs.length >= 1)

  // includeMessages: false skips listTicketMessages completely and returns phase/assignee/activity/settled.
  let listMessagesCalls = 0
  const origListMessages = h.hub.apiDeps.queries.listTicketMessages
  h.hub.apiDeps.queries.listTicketMessages = (ticketId: string, after: number) => {
    listMessagesCalls++
    return origListMessages(ticketId, after)
  }
  try {
    const noMsgs = await h.call('/api/v1/updates', {
      ref: done.ticketId,
      after: 0,
      activityAfter: 0,
      waitMs: 0,
      includeMessages: false,
    })
    assert.equal(noMsgs.status, 200)
    assert.equal(listMessagesCalls, 0)
    assert.deepEqual(noMsgs.body.messages, [])
    assert.equal(noMsgs.body.cursor, 0)
    assert.equal(noMsgs.body.ticketId, done.ticketId)
    assert.ok(noMsgs.body.phase)
    assert.deepEqual(noMsgs.body.assignee, convo.body.assignee)
    assert.equal(noMsgs.body.settled, true)
    assert.ok(Array.isArray(noMsgs.body.activity))
  } finally {
    h.hub.apiDeps.queries.listTicketMessages = origListMessages
  }

  // Invalid inputsAfter (negative, boolean, whitespace, non-integer) returns 400.
  for (const invalid of [-1, true, false, '   ', 'abc', 1.5, []]) {
    const badCursor = await h.call('/api/v1/updates', {
      ref: done.ticketId,
      inputsAfter: invalid,
      waitMs: 0,
    })
    assert.equal(badCursor.status, 400, `expected 400 for inputsAfter=${JSON.stringify(invalid)}`)
  }

  // inputsAfter: 0 skips the origin trigger and returns empty inputs + inputsCursor: 0 before any follow-up.
  const initialDelta = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    waitMs: 0,
    includeMessages: false,
    inputsAfter: 0,
  })
  assert.equal(initialDelta.status, 200)
  assert.deepEqual(initialDelta.body.inputs, [])
  assert.equal(initialDelta.body.inputsCursor, 0)

  // Add two follow-up replies with images so input rows are created.
  const rep1 = await h.call('/api/v1/reply', {
    ticketId: done.ticketId,
    text: 'follow-up one',
    requestId: 'r-cur-1',
    images: [{ data: PNG_1PX, mimeType: 'image/png' }],
  })
  assert.equal(rep1.status, 200)
  await follow(h, done.ticketId)

  const afterZero = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    waitMs: 0,
    includeMessages: false,
    inputsAfter: 0,
  })
  assert.equal(afterZero.status, 200)
  assert.equal(afterZero.body.inputs.length, 1)
  assert.match(afterZero.body.inputs[0].id, /^input:\d+$/)
  assert.equal(afterZero.body.inputs[0].text, 'follow-up one')
  const cursor1 = afterZero.body.inputsCursor as number
  assert.ok(Number.isInteger(cursor1) && cursor1 > 0)

  // Polling again with inputsAfter: cursor1 returns 0 inputs.
  const idleAfter1 = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    waitMs: 0,
    includeMessages: false,
    inputsAfter: cursor1,
  })
  assert.equal(idleAfter1.status, 200)
  assert.deepEqual(idleAfter1.body.inputs, [])
  assert.equal(idleAfter1.body.inputsCursor, cursor1)

  // Second follow-up reply produces a higher numeric input ID.
  const rep2 = await h.call('/api/v1/reply', {
    ticketId: done.ticketId,
    text: 'follow-up two',
    requestId: 'r-cur-2',
    images: [{ data: PNG_1PX, mimeType: 'image/png' }],
  })
  assert.equal(rep2.status, 200)
  await follow(h, done.ticketId)

  const afterCursor1 = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    waitMs: 0,
    includeMessages: false,
    inputsAfter: cursor1,
  })
  assert.equal(afterCursor1.status, 200)
  assert.equal(afterCursor1.body.inputs.length, 1)
  assert.equal(afterCursor1.body.inputs[0].text, 'follow-up two')
  const cursor2 = afterCursor1.body.inputsCursor as number
  assert.ok(cursor2 > cursor1)

  // Incremental listTicketInputs(ticketId, after) must preserve chronological `at` for
  // trigger_id = NULL inputs (e.g. ask_user_question answers / notices) instead of
  // falling back to ticket.createdAt.
  const db = new DatabaseSync(h.dbPath)
  try {
    const row = db.prepare('SELECT created_at FROM ticket WHERE id = ?').get(done.ticketId) as {
      created_at: number
    }
    const laterAt = row.created_at + 60_000
    const laterTrigId = 'gui:reply:r-cur-later'
    db.prepare(
      'INSERT INTO trigger (id, thread_id, data, disposition, received_at) VALUES (?, ?, ?, ?, ?)',
    ).run(
      laterTrigId,
      'cli:ticket-thread',
      JSON.stringify({
        id: laterTrigId,
        source: 'gui',
        threadUrl: 'cli:ticket-thread',
        actor: { login: 'alice' },
        text: 'later trigger input',
        meta: {},
      }),
      'accepted',
      laterAt,
    )
    const insertedLater = db
      .prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)')
      .run(
        done.ticketId,
        laterTrigId,
        JSON.stringify({
          source: 'gui',
          author: 'alice',
          url: 'cli:ticket-thread',
          text: 'later trigger input',
        }),
      )
    const laterInputId = Number(insertedLater.lastInsertRowid)

    db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, NULL, ?)').run(
      done.ticketId,
      JSON.stringify({
        source: 'superagent',
        author: 'alice',
        url: '',
        text: 'question answer without trigger',
      }),
    )

    const deltaNullTrigger = await h.call('/api/v1/updates', {
      ref: done.ticketId,
      waitMs: 0,
      includeMessages: false,
      inputsAfter: laterInputId,
    })
    assert.equal(deltaNullTrigger.status, 200)
    assert.equal(deltaNullTrigger.body.inputs.length, 1)
    assert.equal(deltaNullTrigger.body.inputs[0].text, 'question answer without trigger')
    assert.equal(deltaNullTrigger.body.inputs[0].at, laterAt)
    assert.ok(deltaNullTrigger.body.inputs[0].at > row.created_at)

    // Must match the full listTicketInputs(ticketId) timestamp for the same row.
    const fullInputs = h.hub.apiDeps.queries.listTicketInputs(done.ticketId)
    const fullMatch = fullInputs.find(
      (i: { id: string; at: number }) => i.id === deltaNullTrigger.body.inputs[0].id,
    )
    assert.ok(fullMatch)
    assert.equal(deltaNullTrigger.body.inputs[0].at, fullMatch.at)
  } finally {
    db.close()
  }
})

test('idle cursored updates payload stays O(1) for a ticket with 100 messages and 5 image inputs', async (t) => {
  const h = await clientHub(t)
  const asked = await h.call('/api/v1/instruct', {
    text: 'origin prompt',
    requestId: 'r-bench-0',
    images: [{ data: PNG_1PX, mimeType: 'image/png' }],
  })
  assert.equal(asked.status, 200)
  const done = await follow(h, asked.body.triggerId)

  // Seed 100 historical messages and 5 follow-up inputs with base64 images directly into the ticket store.
  const db = new DatabaseSync(h.dbPath)
  try {
    const thread = h.hub.apiDeps.queries.listClientThreads(done.ticketId)[0]
    assert.ok(thread)
    const msgBody = 'Historical agent update '.repeat(20)
    const insertMsg = db.prepare('INSERT INTO cli_message (thread, body, at) VALUES (?, ?, ?)')
    for (let i = 0; i < 100; i++) {
      insertMsg.run(thread, `${msgBody}#${i}`, 10_000 + i)
    }
    const largeImageData = Buffer.alloc(12_000, 0x41).toString('base64')
    const insertTrigger = db.prepare(
      'INSERT INTO trigger (id, thread_id, data, disposition, received_at) VALUES (?, ?, ?, ?, ?)',
    )
    const insertInput = db.prepare(
      'INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)',
    )
    for (let i = 1; i <= 5; i++) {
      const trigId = `gui:reply:bench-img-${i}`
      insertTrigger.run(
        trigId,
        thread,
        JSON.stringify({
          id: trigId,
          source: 'gui',
          threadUrl: thread,
          actor: { login: 'alice' },
          text: `image input ${i}`,
          meta: {
            images: [{ data: largeImageData, mimeType: 'image/png', bytes: 12_000 }],
          },
        }),
        'accepted',
        20_000 + i,
      )
      insertInput.run(
        done.ticketId,
        trigId,
        JSON.stringify({
          source: 'gui',
          author: 'alice',
          url: thread,
          text: `image input ${i}`,
        }),
      )
    }
  } finally {
    db.close()
  }

  // Baseline (before): uncursored after=0 + includeInputs=true transfers all 100+ messages and all 5+ image inputs.
  const fullPoll = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    waitMs: 0,
    includeInputs: true,
  })
  assert.equal(fullPoll.status, 200)
  assert.ok(fullPoll.body.messages.length >= 100)
  assert.ok(fullPoll.body.inputs.length >= 5)
  const fullPayloadBytes = Buffer.byteLength(JSON.stringify(fullPoll.body), 'utf8')

  // After: cursored idle poll transfers zero historical messages and zero prior inputs/images.
  const idlePoll = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: fullPoll.body.cursor,
    activityAfter: 0,
    waitMs: 0,
    inputsAfter: fullPoll.body.inputsCursor,
  })
  assert.equal(idlePoll.status, 200)
  assert.deepEqual(idlePoll.body.messages, [])
  assert.deepEqual(idlePoll.body.inputs, [])
  const idlePayloadBytes = Buffer.byteLength(JSON.stringify(idlePoll.body), 'utf8')

  // Router status-only poll with includeMessages: false also stays O(1).
  const statusOnlyPoll = await h.call('/api/v1/updates', {
    ref: done.ticketId,
    after: 0,
    waitMs: 0,
    includeMessages: false,
  })
  assert.equal(statusOnlyPoll.status, 200)
  assert.deepEqual(statusOnlyPoll.body.messages, [])
  const statusOnlyBytes = Buffer.byteLength(JSON.stringify(statusOnlyPoll.body), 'utf8')

  assert.ok(
    fullPayloadBytes > 100_000,
    `expected uncursored payload > 100KB, got ${fullPayloadBytes}`,
  )
  assert.ok(
    idlePayloadBytes < 2_048,
    `expected cursored idle payload < 2KB, got ${idlePayloadBytes}`,
  )
  assert.ok(
    statusOnlyBytes < 2_048,
    `expected includeMessages=false payload < 2KB, got ${statusOnlyBytes}`,
  )
})

test('activity arriving after a run ended is dropped, not shown', async (t) => {
  // An Executor whose stream is still flushing when the run closes can report late.
  const ex: Executor = new (class implements Executor {
    events?: ExecutorEvents
    attach(e: ExecutorEvents) {
      this.events = e
    }
    launch(spec: AssignmentSpec) {
      queueMicrotask(() => {
        this.events!.started(spec.assignmentId, 'sess-1')
        this.events!.accepted(spec.assignmentId)
        this.events!.report(spec.assignmentId, { status: 'ready', summary: 'done' })
        this.events!.ended(spec.assignmentId, { reason: 'turn_end' })
        this.events!.activity?.(spec.assignmentId, { kind: 'text', text: 'too late' })
        this.events!.activity?.('A-bogus', { kind: 'tool', text: 'Read' })
      })
    }
    cancel() {}
    busy() {
      return false
    }
    async idle() {}
    async close() {}
  })()
  const h = await clientHub(t, { overrides: { executor: ex } })

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'r-1' })
  const done = await follow(h, asked.body.triggerId)

  const convo = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  assert.deepEqual(convo.body.activity, [])
})

test('instruct, conversation, and roles API stream human, role, and router bubbles in the main session', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'w-rev',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['reviewer.readonly'],
      capabilities: ['tools:readonly'],
    },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Code it.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'review',
    },
    {
      name: 'reviewer',
      prompt: 'Review it.',
      model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
      workers: ['w-rev'],
      collaboration: 'solo',
    },
    {
      name: 'researcher',
      prompt: 'Research it.',
      model: {
        provider: { name: 'anthropic', kind: 'approved_saas' },
        modelId: 'claude-sonnet-5-5',
      },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  ]
  const wCoder = new ScriptedAgent((ctx) => [
    { type: 'text', text: 'working' },
    {
      type: 'report',
      status: 'ready',
      summary: ctx.resumeRef ? 'Committed feature X' : 'Built feature X',
    },
    { type: 'turn_end' },
  ])
  const wRev = new ScriptedAgent(() => [
    { type: 'text', text: 'checking' },
    { type: 'report', status: 'ready', verdict: 'approve', summary: 'Looks clean' },
    { type: 'turn_end' },
  ])
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': wCoder, 'w-rev': wRev },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      settings: {
        ...DEFAULT_SETTINGS,
        defaultRole: 'coder',
        placement: {
          ...DEFAULT_SETTINGS.placement,
          classes: {
            'coder.high': { needs: ['tools:write'] },
            'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['tools:write'] },
          },
        },
        review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
      },
      roles,
    },
  })

  const rolesRes = await h.call('/api/v1/roles', {})
  assert.equal(rolesRes.status, 200)
  assert.deepEqual(
    rolesRes.body.roles.map((r: { name: string }) => r.name),
    ['coder', 'reviewer', 'researcher'],
  )
  assert.deepEqual(
    rolesRes.body.profiles.map((p: { id: string }) => p.id),
    ['w-coder', 'w-rev'],
  )

  const inst = await h.call('/api/v1/instruct', { text: 'ship feature X', requestId: 'inst-1' })
  assert.equal(inst.status, 200)
  assert.equal(inst.body.disposition, 'queued')
  const done = await follow(h, inst.body.triggerId)
  assert.equal(done.phase, 'ended')

  const convo = await h.call('/api/v1/conversation', { after: 0 })
  assert.equal(convo.status, 200)
  const items = convo.body.items as {
    id: number
    speaker: string
    author: string
    role?: string
    ticketId?: string
    replyToId?: number
    verdict?: string
    status?: string
    text: string
    taskCard?: { event: string; summary: string; phase: string }
  }[]
  const personItem = items.find(
    (i) => i.speaker === 'person' && i.author === 'alice' && i.text === 'ship feature X',
  )
  assert.ok(personItem)
  assert.equal(personItem.ticketId, done.ticketId)
  const coderItem = items.find(
    (i) => i.speaker === 'role' && i.role === 'coder' && i.status === 'ready',
  )
  assert.ok(coderItem)
  assert.ok(
    items.some((i) => i.speaker === 'role' && i.role === 'reviewer' && i.verdict === 'approve'),
  )
  // A dispatch announcement card is the only Router row: no Router prose for a solo role.
  const dispatchCard = items.find((i) => i.speaker === 'router')
  assert.ok(dispatchCard)
  assert.equal(dispatchCard.taskCard?.event, 'dispatched')
  assert.equal(dispatchCard.ticketId, done.ticketId)
  assert.ok(
    items.filter((i) => i.speaker === 'router').length === 1,
    'Router adds no prose, only the dispatch card',
  )
  assert.ok(!items.some((i) => /^(On it — tracking as T-|已接单，工单号 T-)/.test(i.text)))

  // Reply quoting a specific conversation item stays on the same ticket and injects quote context.
  const rep = await h.call('/api/v1/reply', {
    ticketId: done.ticketId,
    text: 'also update docs',
    requestId: 'rep-1',
    replyToId: coderItem.id,
  })
  assert.equal(rep.status, 200)
  await follow(h, rep.body.triggerId)
  const convo2 = await h.call('/api/v1/conversation', { after: convo.body.cursor })
  const repPerson = (convo2.body.items as typeof items).find(
    (i) => i.speaker === 'person' && i.text === 'also update docs',
  )
  assert.equal(repPerson?.replyToId, coderItem.id)
  assert.equal(repPerson?.ticketId, done.ticketId)
  const msgs = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  assert.ok(
    msgs.body.inputs.some((inp: { text: string }) =>
      inp.text.includes(`[Replying to #${coderItem.id} (coder):`),
    ),
  )

  // Instruct with fork + replyToId starts a brand-new ticket linked via replyToId.
  const forked = await h.call('/api/v1/instruct', {
    text: 'fork a separate experiment',
    requestId: 'inst-fork-1',
    replyToId: coderItem.id,
    fork: true,
  })
  assert.equal(forked.status, 200)
  const forkedDone = await follow(h, forked.body.triggerId)
  assert.notEqual(forkedDone.ticketId, done.ticketId)
  const convo3 = await h.call('/api/v1/conversation', { after: convo2.body.cursor })
  const forkPerson = (convo3.body.items as typeof items).find(
    (i) => i.speaker === 'person' && i.text === 'fork a separate experiment',
  )
  assert.equal(forkPerson?.replyToId, coderItem.id)
  assert.equal(forkPerson?.ticketId, forkedDone.ticketId)
})

test('roles/save creates, updates, validates, and deletes roles with admin check and callback', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'w-rev',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['reviewer.readonly'],
      capabilities: ['tools:readonly'],
    },
  ]
  const persisted: RoleConfig[][] = []
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': new ScriptedAgent(() => []), 'w-rev': new ScriptedAgent(() => []) },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      settings: {
        ...DEFAULT_SETTINGS,
        placement: {
          ...DEFAULT_SETTINGS.placement,
          classes: {
            'coder.high': { needs: ['tools:write'] },
            'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['tools:write'] },
          },
        },
        review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
      },
      roles: [
        {
          name: 'reviewer',
          prompt: 'Review it.',
          model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
          workers: ['w-rev'],
          collaboration: 'solo',
        },
      ],
      onRolesChanged: (next) => persisted.push(next),
    },
  })

  // Non-admin cannot edit roles.
  const denied = await h.call(
    '/api/v1/roles/save',
    {
      role: {
        name: 'coder',
        prompt: 'Code.',
        model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude' },
        workers: ['w-coder'],
        collaboration: 'solo',
      },
    },
    h.tokens.bob,
  )
  assert.equal(denied.status, 403)

  // Validation errors return 400.
  const bad = await h.call('/api/v1/roles/save', {
    role: {
      name: 'coder',
      prompt: 'Code.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude' },
      workers: ['missing-worker'],
      collaboration: 'solo',
    },
  })
  assert.equal(bad.status, 400)
  assert.match(bad.body.error, /unknown worker profile missing-worker/)

  // Admin can add a role and update it in place.
  const added = await h.call('/api/v1/roles/save', {
    role: {
      name: 'coder',
      avatar: '🧑‍💻',
      prompt: 'Code cleanly.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'review',
      maxRework: 4,
    },
  })
  assert.equal(added.status, 200)
  assert.deepEqual(
    added.body.roles.map((r: { name: string }) => r.name),
    ['reviewer', 'coder'],
  )
  assert.equal(added.body.roles[1].avatar, '🧑‍💻')
  assert.equal(added.body.roles[1].maxRework, 4)

  const edited = await h.call('/api/v1/roles/save', {
    renameFrom: 'coder',
    role: {
      name: 'builder',
      avatar: '🔍',
      prompt: 'Build cleanly.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  })
  assert.equal(edited.status, 200)
  assert.deepEqual(
    edited.body.roles.map((r: { name: string }) => r.name),
    ['reviewer', 'builder'],
  )
  assert.equal(edited.body.roles[1].avatar, '🔍')

  // Deleting removes it cleanly and calls onRolesChanged.
  const deleted = await h.call('/api/v1/roles/save', { delete: 'builder' })
  assert.equal(deleted.status, 200)
  assert.deepEqual(
    deleted.body.roles.map((r: { name: string }) => r.name),
    ['reviewer'],
  )
  assert.equal(persisted.length, 3)
  assert.deepEqual(
    persisted.at(-1)?.map((r) => r.name),
    ['reviewer'],
  )
})

test('projects and projects/save manage local and git projects, validate ownerRole, and sync on role rename/delete', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const persistedProjects: ProjectConfig[][] = []
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': new ScriptedAgent(() => []) },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      roles: [
        {
          name: 'coder',
          prompt: 'Code.',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['w-coder'],
          collaboration: 'solo',
        },
      ],
      projects: [{ name: 'existing', kind: 'local', path: '/tmp/existing', ownerRole: 'coder' }],
      onProjectsChanged: (next) => persistedProjects.push(next),
    },
  })

  // Any authenticated user can list projects.
  const listed = await h.call('/api/v1/projects', {}, h.tokens.bob)
  assert.equal(listed.status, 200)
  assert.match(listed.body.projects[0]?.id ?? '', /^prj_[0-9a-f]{12}$/)
  assert.deepEqual(
    (listed.body.projects as Array<Record<string, unknown>>).map(({ id: _id, ...rest }) => rest),
    [{ name: 'existing', kind: 'local', path: '/tmp/existing', ownerRole: 'coder' }],
  )

  // Non-admin cannot save/delete projects.
  const denied = await h.call(
    '/api/v1/projects/save',
    { project: { name: 'api', kind: 'local', path: '/tmp/api' } },
    h.tokens.bob,
  )
  assert.equal(denied.status, 403)

  // Validation errors return 400.
  const bad = await h.call('/api/v1/projects/save', {
    project: { name: 'api', kind: 'local', path: '/tmp/api', ownerRole: 'missing-role' },
  })
  assert.equal(bad.status, 400)
  assert.match(bad.body.error, /unknown owner role missing-role/)

  // Admin can add a git project and rename/edit it.
  const added = await h.call('/api/v1/projects/save', {
    project: {
      name: 'web',
      kind: 'git',
      gitUrl: 'https://github.com/acme/web.git',
      branch: 'main',
      ownerRole: 'coder',
      description: 'Web frontend',
    },
  })
  assert.equal(added.status, 200)
  assert.deepEqual(
    added.body.projects.map((p: { name: string }) => p.name),
    ['existing', 'web'],
  )
  assert.equal(added.body.projects[1].gitUrl, 'https://github.com/acme/web.git')
  assert.equal(added.body.projects[1].branch, 'main')

  // Renaming the owner role updates existing projects' ownerRole automatically.
  const renamedRole = await h.call('/api/v1/roles/save', {
    renameFrom: 'coder',
    role: {
      name: 'engineer',
      prompt: 'Code.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  })
  assert.equal(renamedRole.status, 200)
  const afterRoleRename = await h.call('/api/v1/projects', {})
  assert.deepEqual(
    afterRoleRename.body.projects.map((p: { ownerRole?: string }) => p.ownerRole),
    ['engineer', 'engineer'],
  )

  // Deleting the owner role clears ownerRole on referencing projects.
  const deletedRole = await h.call('/api/v1/roles/save', { delete: 'engineer' })
  assert.equal(deletedRole.status, 200)
  const afterRoleDelete = await h.call('/api/v1/projects', {})
  assert.deepEqual(
    afterRoleDelete.body.projects.map((p: { ownerRole?: string }) => p.ownerRole),
    [undefined, undefined],
  )

  // Admin can delete a project; deleting missing returns 404.
  const notFound = await h.call('/api/v1/projects/save', { delete: 'ghost' })
  assert.equal(notFound.status, 404)
  const deleted = await h.call('/api/v1/projects/save', { delete: 'web' })
  assert.equal(deleted.status, 200)
  assert.deepEqual(
    deleted.body.projects.map((p: { name: string }) => p.name),
    ['existing'],
  )
  assert.ok(persistedProjects.length >= 3)
})

test('roles/save and projects/save push hub.changed events over /api/v1/ws', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': new ScriptedAgent(() => []) },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      roles: [
        {
          name: 'coder',
          prompt: 'Code.',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['w-coder'],
          collaboration: 'solo',
        },
      ],
      projects: [{ name: 'existing', kind: 'local', path: '/tmp/existing', ownerRole: 'coder' }],
    },
  })
  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(h.tokens.alice)}`,
  )
  await new Promise<void>((r, j) => {
    ws.onopen = () => r()
    ws.onerror = j
  })
  t.after(() => ws.close())
  const pushed: { event?: string; kind?: string }[] = []
  ws.addEventListener('message', (ev) => {
    const parsed = JSON.parse(String(ev.data))
    if (parsed.event === 'hub.changed') pushed.push(parsed)
  })
  const waitForKinds = async (kinds: string[]) => {
    const deadline = Date.now() + 2000
    while (Date.now() < deadline) {
      if (kinds.every((k) => pushed.some((p) => p.kind === k))) return
      await new Promise((r) => setTimeout(r, 10))
    }
    assert.fail(`missing hub.changed kinds ${kinds.join(', ')} in ${JSON.stringify(pushed)}`)
  }

  const added = await h.call('/api/v1/projects/save', {
    project: {
      name: 'web',
      kind: 'git',
      gitUrl: 'https://github.com/acme/web.git',
      ownerRole: 'coder',
    },
  })
  assert.equal(added.status, 200)
  await waitForKinds(['projects'])

  // Renaming the owner role notifies both roles and the cascaded projects owner update.
  const renamed = await h.call('/api/v1/roles/save', {
    renameFrom: 'coder',
    role: {
      name: 'engineer',
      prompt: 'Code.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  })
  assert.equal(renamed.status, 200)
  await waitForKinds(['roles', 'projects'])
})

test('fs/dirs lists subdirectories read-only for admins and enforces permissions and validation', async (t) => {
  const h = await clientHub(t)
  const root = tempDir('sa-fs-browse-')
  const alphaGit = join(root, 'alpha-repo')
  const betaDir = join(root, 'BetaDir')
  const hiddenDir = join(root, '.hidden-dir')
  const plainFile = join(root, 'README.md')
  mkdirSync(join(alphaGit, '.git'), { recursive: true })
  mkdirSync(betaDir, { recursive: true })
  mkdirSync(hiddenDir, { recursive: true })
  writeFileSync(plainFile, '# hi\n', 'utf8')

  // Non-admin user is rejected with 403.
  const denied = await h.call('/api/v1/fs/dirs', { path: root }, h.tokens.bob)
  assert.equal(denied.status, 403)

  // Admin gets subdirectories sorted case-insensitively, hidden omitted, files omitted, .git flagged.
  const res = await h.call('/api/v1/fs/dirs', { path: root })
  assert.equal(res.status, 200)
  assert.equal(res.body.path, resolve(root))
  assert.equal(res.body.home, homedir())
  assert.equal(res.body.parent, dirname(resolve(root)))
  assert.equal(res.body.isGit, false)
  assert.equal(res.body.truncated, false)
  assert.deepEqual(res.body.entries, [
    { name: 'alpha-repo', path: join(resolve(root), 'alpha-repo'), isGit: true },
    { name: 'BetaDir', path: join(resolve(root), 'BetaDir'), isGit: false },
  ])

  // Selecting inside a git directory reports isGit: true on the listing itself.
  const insideGit = await h.call('/api/v1/fs/dirs', { path: alphaGit })
  assert.equal(insideGit.status, 200)
  assert.equal(insideGit.body.isGit, true)

  // showHidden reveals dot-directories.
  const withHidden = await h.call('/api/v1/fs/dirs', { path: root, showHidden: true })
  assert.equal(withHidden.status, 200)
  assert.deepEqual(
    withHidden.body.entries.map((e: { name: string }) => e.name),
    ['.hidden-dir', 'alpha-repo', 'BetaDir'],
  )

  // Empty/omitted path defaults to home directory.
  const homeRes = await h.call('/api/v1/fs/dirs', {})
  assert.equal(homeRes.status, 200)
  assert.equal(homeRes.body.path, homedir())

  // Missing path, unsupported ~user tilde, and non-directory file return 400.
  const missing = await h.call('/api/v1/fs/dirs', { path: join(root, 'does-not-exist') })
  assert.equal(missing.status, 400)
  const badTilde = await h.call('/api/v1/fs/dirs', { path: '~otheruser/docs' })
  assert.equal(badTilde.status, 400)
  const notDir = await h.call('/api/v1/fs/dirs', { path: plainFile })
  assert.equal(notDir.status, 400)
})

test('fs/entries lists directories and files read-only for admins with permissions and hidden toggle', async (t) => {
  const h = await clientHub(t)
  const root = tempDir('sa-fs-entries-')
  const repoDir = join(root, 'repo-alpha')
  mkdirSync(join(repoDir, '.git'), { recursive: true })
  mkdirSync(join(root, '.hidden-folder'), { recursive: true })
  writeFileSync(join(root, '.secret-dotfile'), 'hidden\n')
  writeFileSync(join(root, 'alpha.ts'), 'export const a = 1\n')
  writeFileSync(join(root, 'Zebra.md'), '# Z\n')

  const denied = await h.call('/api/v1/fs/entries', { path: root }, h.tokens.bob)
  assert.equal(denied.status, 403)

  const res = await h.call('/api/v1/fs/entries', { path: root })
  assert.equal(res.status, 200)
  assert.equal(res.body.path, root)
  assert.deepEqual(
    res.body.entries.map((e: { name: string; kind: string; isGit?: boolean }) => ({
      name: e.name,
      kind: e.kind,
      isGit: Boolean(e.isGit),
    })),
    [
      { name: 'repo-alpha', kind: 'dir', isGit: true },
      { name: 'alpha.ts', kind: 'file', isGit: false },
      { name: 'Zebra.md', kind: 'file', isGit: false },
    ],
  )
  const alphaEntry = res.body.entries.find((e: { name: string }) => e.name === 'alpha.ts')
  assert.equal(alphaEntry.sizeBytes, 'export const a = 1\n'.length)

  const withHidden = await h.call('/api/v1/fs/entries', { path: root, showHidden: true })
  assert.equal(withHidden.status, 200)
  assert.deepEqual(
    withHidden.body.entries.map((e: { name: string; kind: string }) => `${e.kind}:${e.name}`),
    [
      'dir:.hidden-folder',
      'dir:repo-alpha',
      'file:.secret-dotfile',
      'file:alpha.ts',
      'file:Zebra.md',
    ],
  )

  const missing = await h.call('/api/v1/fs/entries', { path: join(root, 'nope') })
  assert.equal(missing.status, 400)
  const badTilde = await h.call('/api/v1/fs/entries', { path: '~other/dir' })
  assert.equal(badTilde.status, 400)
  const notDir = await h.call('/api/v1/fs/entries', { path: join(root, 'alpha.ts') })
  assert.equal(notDir.status, 400)
})

test('fs/search searches local projects, ignores .git and node_modules, and gates custom paths to admins', async (t) => {
  const projA = tempDir('sa-search-a-')
  const projB = tempDir('sa-search-b-')
  const hostOutside = tempDir('sa-search-outside-')
  mkdirSync(join(projA, 'src', 'hub'), { recursive: true })
  mkdirSync(join(projA, '.git', 'objects'), { recursive: true })
  mkdirSync(join(projA, 'node_modules', 'pkg'), { recursive: true })
  mkdirSync(join(projB, 'lib'), { recursive: true })
  writeFileSync(join(projA, 'src', 'hub', 'router.ts'), 'export {}\n')
  writeFileSync(join(projA, '.git', 'objects', 'router.ts'), 'ignored\n')
  writeFileSync(join(projA, 'node_modules', 'pkg', 'router.ts'), 'ignored\n')
  writeFileSync(join(projB, 'lib', 'main.dart'), 'void main() {}\n')
  writeFileSync(join(hostOutside, 'host-notes.txt'), 'outside\n')

  const projects: ProjectConfig[] = [
    { name: 'backend', kind: 'local', path: projA },
    { name: 'gui', kind: 'local', path: projB },
  ]
  const h = await clientHub(t, { overrides: { projects } })

  // Authenticated non-admin can search inside configured local projects, excluding .git/node_modules.
  const searchBackend = await h.call(
    '/api/v1/fs/search',
    { project: 'backend', query: 'router' },
    h.tokens.bob,
  )
  assert.equal(searchBackend.status, 200)
  assert.deepEqual(
    searchBackend.body.matches.map((m: { relativePath: string; project?: string }) => ({
      relativePath: m.relativePath,
      project: m.project,
    })),
    [{ relativePath: 'src/hub/router.ts', project: 'backend' }],
  )

  // Search across all configured projects when `project` omitted.
  const searchAll = await h.call('/api/v1/fs/search', { query: 'main' }, h.tokens.bob)
  assert.equal(searchAll.status, 200)
  assert.equal(searchAll.body.matches.length, 1)
  assert.equal(searchAll.body.matches[0].project, 'gui')
  assert.equal(searchAll.body.matches[0].name, 'main.dart')

  // Non-admin cannot pass an arbitrary custom host path outside configured projects.
  const nonAdminCustom = await h.call(
    '/api/v1/fs/search',
    { path: hostOutside, query: 'host' },
    h.tokens.bob,
  )
  assert.equal(nonAdminCustom.status, 403)

  // Admin can search an explicit custom host path.
  const adminCustom = await h.call('/api/v1/fs/search', { path: hostOutside, query: 'host' })
  assert.equal(adminCustom.status, 200)
  assert.equal(adminCustom.body.matches[0].name, 'host-notes.txt')
})

test('fs/entries permits non-admin inside registered local projects but clamps parent and escaping symlinks', async (t) => {
  const projDir = tempDir('sa-entries-proj-')
  const outsideDir = tempDir('sa-entries-outside-')
  mkdirSync(join(projDir, 'sub'), { recursive: true })
  writeFileSync(join(projDir, 'sub', 'inner.txt'), 'inner\n')
  writeFileSync(join(outsideDir, 'secret.txt'), 'secret\n')
  symlinkSync(outsideDir, join(projDir, 'escape-link'))
  symlinkSync(join(projDir, 'sub'), join(projDir, 'inside-link'))

  const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  // Non-admin can list inside the project root; escaping symlink filtered out, inside symlink kept.
  const res = await h.call('/api/v1/fs/entries', { path: projDir }, h.tokens.bob)
  assert.equal(res.status, 200)
  const names = res.body.entries.map((e: { name: string }) => e.name).sort()
  assert.deepEqual(names, ['inside-link', 'sub'])
  // At the project root itself, parent traversal above the root is clamped.
  assert.equal(res.body.parent, null)

  // Non-admin can list a subdirectory inside the project and parent points within project.
  const subRes = await h.call('/api/v1/fs/entries', { path: join(projDir, 'sub') }, h.tokens.bob)
  assert.equal(subRes.status, 200)
  assert.ok(subRes.body.parent !== null)

  // Non-admin without a path is rejected.
  const noPath = await h.call('/api/v1/fs/entries', {}, h.tokens.bob)
  assert.equal(noPath.status, 403)

  // Non-admin cannot list outside the project.
  const outside = await h.call('/api/v1/fs/entries', { path: outsideDir }, h.tokens.bob)
  assert.equal(outside.status, 403)

  // Non-admin cannot browse through an escaping symlink even if it lives inside the project.
  const viaSymlink = await h.call(
    '/api/v1/fs/entries',
    { path: join(projDir, 'escape-link') },
    h.tokens.bob,
  )
  assert.equal(viaSymlink.status, 403)

  // Admin is unaffected: can browse anywhere and sees the symlink entries.
  const adminRes = await h.call('/api/v1/fs/entries', { path: projDir })
  assert.equal(adminRes.status, 200)
  assert.ok(adminRes.body.parent !== null || projDir === '/')
  const adminNames = adminRes.body.entries.map((e: { name: string }) => e.name).sort()
  assert.deepEqual(adminNames, ['escape-link', 'inside-link', 'sub'])
})

test('fs/read previews text, truncation, binary, images and enforces non-admin project boundaries', async (t) => {
  const projDir = tempDir('sa-read-proj-')
  const outsideDir = tempDir('sa-read-outside-')
  mkdirSync(projDir, { recursive: true })
  mkdirSync(outsideDir, { recursive: true })
  writeFileSync(join(projDir, 'hello.txt'), 'hello 世界\nline2\n')
  writeFileSync(join(projDir, 'big.txt'), 'x'.repeat(4096))
  writeFileSync(
    join(projDir, 'data.bin'),
    Buffer.concat([Buffer.from('abc'), Buffer.from([0]), Buffer.from('def')]),
  )
  // Tiny valid PNG header bytes + padding.
  const png = Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    Buffer.alloc(64, 7),
  ])
  writeFileSync(join(projDir, 'pic.png'), png)
  mkdirSync(join(projDir, 'adir'), { recursive: true })
  writeFileSync(join(outsideDir, 'host.txt'), 'host\n')
  symlinkSync(join(outsideDir, 'host.txt'), join(projDir, 'escape.txt'))

  const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  // UTF-8 text round-trip.
  const text = await h.call('/api/v1/fs/read', { path: join(projDir, 'hello.txt') }, h.tokens.bob)
  assert.equal(text.status, 200)
  assert.equal(text.body.kind, 'text')
  assert.equal(text.body.encoding, 'utf8')
  assert.equal(text.body.content, 'hello 世界\nline2\n')
  assert.equal(text.body.truncated, false)
  assert.equal(text.body.name, 'hello.txt')

  // Truncation when the file exceeds maxBytes.
  const truncated = await h.call(
    '/api/v1/fs/read',
    { path: join(projDir, 'big.txt'), maxBytes: 2048 },
    h.tokens.bob,
  )
  assert.equal(truncated.status, 200)
  assert.equal(truncated.body.kind, 'text')
  assert.equal(truncated.body.content.length, 2048)
  assert.equal(truncated.body.truncated, true)
  assert.equal(truncated.body.sizeBytes, 4096)

  // Binary detection via NUL byte.
  const bin = await h.call('/api/v1/fs/read', { path: join(projDir, 'data.bin') }, h.tokens.bob)
  assert.equal(bin.status, 200)
  assert.equal(bin.body.kind, 'binary')
  assert.equal(bin.body.content, undefined)

  // Image returns base64.
  const img = await h.call('/api/v1/fs/read', { path: join(projDir, 'pic.png') }, h.tokens.bob)
  assert.equal(img.status, 200)
  assert.equal(img.body.kind, 'image')
  assert.equal(img.body.mime, 'image/png')
  assert.equal(img.body.encoding, 'base64')
  assert.equal(Buffer.from(img.body.content, 'base64').length, png.length)

  // Oversized images become binary+truncated.
  const bigImg = join(projDir, 'huge.png')
  writeFileSync(bigImg, Buffer.concat([png, Buffer.alloc(5 * 1024 * 1024, 1)]))
  const huge = await h.call('/api/v1/fs/read', { path: bigImg }, h.tokens.bob)
  assert.equal(huge.status, 200)
  assert.equal(huge.body.kind, 'binary')
  assert.equal(huge.body.truncated, true)
  assert.equal(huge.body.content, undefined)

  // Directories and missing files rejected.
  const dir = await h.call('/api/v1/fs/read', { path: join(projDir, 'adir') }, h.tokens.bob)
  assert.equal(dir.status, 400)
  const missing = await h.call('/api/v1/fs/read', { path: join(projDir, 'nope.txt') }, h.tokens.bob)
  assert.equal(missing.status, 400)
  const empty = await h.call('/api/v1/fs/read', {}, h.tokens.bob)
  assert.equal(empty.status, 400)

  // Non-admin cannot read outside projects or through escaping symlinks.
  const outside = await h.call(
    '/api/v1/fs/read',
    { path: join(outsideDir, 'host.txt') },
    h.tokens.bob,
  )
  assert.equal(outside.status, 403)
  const escape = await h.call(
    '/api/v1/fs/read',
    { path: join(projDir, 'escape.txt') },
    h.tokens.bob,
  )
  assert.equal(escape.status, 403)

  // Admin can read host paths.
  const adminOutside = await h.call('/api/v1/fs/read', { path: join(outsideDir, 'host.txt') })
  assert.equal(adminOutside.status, 200)
  assert.equal(adminOutside.body.content, 'host\n')
})

test('fs/entries and fs/read do not leak host path existence to non-admins', async (t) => {
  const projDir = tempDir('sa-probe-proj-')
  mkdirSync(projDir, { recursive: true })
  const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  // Probing a path outside the project must be 403 regardless of whether it
  // exists on the host (no existence oracle via 400 vs 403).
  for (const probe of ['/definitely-does-not-exist-sa-xyz', join(projDir, '..')]) {
    const entries = await h.call('/api/v1/fs/entries', { path: probe }, h.tokens.bob)
    assert.equal(entries.status, 403)
    const read = await h.call('/api/v1/fs/read', { path: join(probe, 'x.txt') }, h.tokens.bob)
    assert.equal(read.status, 403)
  }
  // Inside-project missing files still yield honest 400s.
  const missing = await h.call('/api/v1/fs/read', { path: join(projDir, 'nope.txt') }, h.tokens.bob)
  assert.equal(missing.status, 400)
})

test('fs/write writes UTF-8 text with mtime conflict guard, size limit, and project/symlink boundaries', async (t) => {
  const projDir = tempDir('sa-write-proj-')
  const outsideDir = tempDir('sa-write-outside-')
  mkdirSync(join(projDir, 'adir'), { recursive: true })
  mkdirSync(outsideDir, { recursive: true })
  const helloPath = join(projDir, 'hello.txt')
  writeFileSync(helloPath, 'hello v1\n')
  chmodSync(helloPath, 0o640)
  const initialStat = statSync(helloPath)
  writeFileSync(join(outsideDir, 'host.txt'), 'host v1\n')
  symlinkSync(join(outsideDir, 'host.txt'), join(projDir, 'escape.txt'))

  const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  // GET /api/v1/fs/write is rejected with 405 Method Not Allowed (POST-only).
  const getWrite = await fetch(`${h.url}/api/v1/fs/write`, {
    method: 'GET',
    headers: { authorization: `Bearer ${h.tokens.bob}` },
  })
  assert.equal(getWrite.status, 405)

  // Read initial mtimeMs.
  const initial = await h.call('/api/v1/fs/read', { path: helloPath }, h.tokens.bob)
  assert.equal(initial.status, 200)
  const initialMtime = initial.body.mtimeMs

  // Missing expectedMtimeMs (without force) rejected with 400.
  const missingMtime = await h.call(
    '/api/v1/fs/write',
    { path: helloPath, content: 'hello v2\n' },
    h.tokens.bob,
  )
  assert.equal(missingMtime.status, 400)

  // Valid write with matching expectedMtimeMs succeeds atomically (temp sibling + rename),
  // preserves permissions, and leaves no temporary sibling files behind.
  const written = await h.call(
    '/api/v1/fs/write',
    { path: helloPath, content: 'hello 世界 v2\n', expectedMtimeMs: initialMtime },
    h.tokens.bob,
  )
  assert.equal(written.status, 200)
  assert.equal(written.body.name, 'hello.txt')
  const expectedV2Size = Buffer.byteLength('hello 世界 v2\n', 'utf8')
  assert.equal(written.body.sizeBytes, expectedV2Size)
  assert.equal(typeof written.body.mtimeMs, 'number')
  assert.equal(readFileSync(helloPath, 'utf8'), 'hello 世界 v2\n')
  const afterStat = statSync(helloPath)
  assert.notEqual(afterStat.ino, initialStat.ino, 'expected atomic rename to replace inode')
  assert.equal(afterStat.mode & 0o777, 0o640, 'expected file permissions to be preserved')
  assert.deepEqual(
    readdirSync(projDir).filter((name) => name.includes('.superagent-tmp-')),
    [],
    'expected no leftover temp files after atomic write',
  )

  // Stale expectedMtimeMs returns HTTP 409 FILE_CONFLICT with currentMtimeMs & currentSizeBytes without overwriting disk.
  const conflict = await h.call(
    '/api/v1/fs/write',
    { path: helloPath, content: 'stale overwrite\n', expectedMtimeMs: initialMtime - 5000 },
    h.tokens.bob,
  )
  assert.equal(conflict.status, 409)
  assert.equal(conflict.body.code, 'FILE_CONFLICT')
  assert.equal(typeof conflict.body.currentMtimeMs, 'number')
  assert.equal(conflict.body.currentSizeBytes, expectedV2Size)
  assert.equal(readFileSync(helloPath, 'utf8'), 'hello 世界 v2\n')

  // Explicit force: true overwrites despite stale expectedMtimeMs.
  const forced = await h.call(
    '/api/v1/fs/write',
    {
      path: helloPath,
      content: 'forced v3\n',
      expectedMtimeMs: initialMtime - 5000,
      force: true,
    },
    h.tokens.bob,
  )
  assert.equal(forced.status, 200)
  assert.equal(readFileSync(helloPath, 'utf8'), 'forced v3\n')

  // Exceeding 512 KiB size limit is rejected with 413 FILE_TOO_LARGE.
  const tooLarge = await h.call(
    '/api/v1/fs/write',
    { path: helloPath, content: 'a'.repeat(512 * 1024 + 1), expectedMtimeMs: forced.body.mtimeMs },
    h.tokens.bob,
  )
  assert.equal(tooLarge.status, 413)
  assert.equal(tooLarge.body.code, 'FILE_TOO_LARGE')

  // Directories and non-existent files are rejected with 400.
  const dirWrite = await h.call(
    '/api/v1/fs/write',
    { path: join(projDir, 'adir'), content: 'x', expectedMtimeMs: 1 },
    h.tokens.bob,
  )
  assert.equal(dirWrite.status, 400)
  const missingWrite = await h.call(
    '/api/v1/fs/write',
    { path: join(projDir, 'nope.txt'), content: 'x', expectedMtimeMs: 1 },
    h.tokens.bob,
  )
  assert.equal(missingWrite.status, 400)

  // Non-admin cannot write outside projects (no existence oracle).
  const outside = await h.call(
    '/api/v1/fs/write',
    { path: join(outsideDir, 'host.txt'), content: 'nope', expectedMtimeMs: 1 },
    h.tokens.bob,
  )
  assert.equal(outside.status, 403)
  assert.equal(outside.body.code, 'CUSTOM_PATH_FORBIDDEN')

  // Symlink resolving outside owning project root fails with 403 CUSTOM_PATH_FORBIDDEN for both non-admin and admin.
  for (const token of [h.tokens.bob, undefined]) {
    const escape = await h.call(
      '/api/v1/fs/write',
      { path: join(projDir, 'escape.txt'), content: 'escaped', expectedMtimeMs: 1, force: true },
      token,
    )
    assert.equal(escape.status, 403)
    assert.equal(escape.body.code, 'CUSTOM_PATH_FORBIDDEN')
  }
  assert.equal(readFileSync(join(outsideDir, 'host.txt'), 'utf8'), 'host v1\n')
})

test('fs/write blocks sensitive files with 403 SENSITIVE_FILE_BLOCKED for both non-admins and admins', async (t) => {
  const projDir = tempDir('sa-write-sens-')
  mkdirSync(projDir, { recursive: true })
  writeFileSync(join(projDir, '.env'), 'SECRET=1\n')
  writeFileSync(join(projDir, 'auth.json'), '{"token":"x"}\n')
  writeFileSync(join(projDir, 'server.key'), 'KEY\n')
  writeFileSync(join(projDir, 'hub.db'), 'DB\n')
  symlinkSync(join(projDir, '.env'), join(projDir, 'alias.txt'))

  const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  for (const rel of ['.env', 'auth.json', 'server.key', 'hub.db', 'alias.txt']) {
    for (const token of [h.tokens.bob, undefined]) {
      const res = await h.call(
        '/api/v1/fs/write',
        { path: join(projDir, rel), content: 'pwned', expectedMtimeMs: 1, force: true },
        token,
      )
      assert.equal(res.status, 403, `expected 403 for ${rel}`)
      assert.equal(
        res.body.code,
        'SENSITIVE_FILE_BLOCKED',
        `expected SENSITIVE_FILE_BLOCKED for ${rel}`,
      )
    }
  }
  assert.equal(readFileSync(join(projDir, '.env'), 'utf8'), 'SECRET=1\n')
})

test('fs/write blocks .git and .superagent metadata paths and symlinks while keeping .superagent readable and read-only git hardened', async (t) => {
  const projDir = tempDir('sa-write-meta-')
  mkdirSync(join(projDir, '.git', 'hooks'), { recursive: true })
  mkdirSync(join(projDir, '.superagent'), { recursive: true })

  const gitConfigPath = join(projDir, '.git', 'config')
  const preCommitPath = join(projDir, '.git', 'hooks', 'pre-commit')
  const launchJsonPath = join(projDir, '.superagent', 'launch.json')
  writeFileSync(gitConfigPath, '[core]\n\trepositoryformatversion = 0\n')
  writeFileSync(preCommitPath, '#!/bin/sh\nexit 0\n')
  writeFileSync(launchJsonPath, '{"servers":[]}\n')
  symlinkSync(gitConfigPath, join(projDir, 'git-config-link.txt'))
  symlinkSync(launchJsonPath, join(projDir, 'launch-link.txt'))

  const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  for (const rel of [
    '.git/config',
    '.git/hooks/pre-commit',
    '.superagent/launch.json',
    'git-config-link.txt',
    'launch-link.txt',
  ]) {
    for (const token of [h.tokens.bob, undefined]) {
      const res = await h.call(
        '/api/v1/fs/write',
        { path: join(projDir, rel), content: 'pwned\n', expectedMtimeMs: 1, force: true },
        token,
      )
      assert.equal(res.status, 403, `expected 403 for ${rel}`)
      assert.equal(
        res.body.code,
        'SENSITIVE_FILE_BLOCKED',
        `expected SENSITIVE_FILE_BLOCKED for ${rel}`,
      )
    }
  }

  assert.equal(readFileSync(gitConfigPath, 'utf8'), '[core]\n\trepositoryformatversion = 0\n')
  assert.equal(readFileSync(preCommitPath, 'utf8'), '#!/bin/sh\nexit 0\n')
  assert.equal(readFileSync(launchJsonPath, 'utf8'), '{"servers":[]}\n')

  // Preview workflows still need to read .superagent/launch.json via fs/read.
  const readLaunch = await h.call('/api/v1/fs/read', { path: launchJsonPath }, h.tokens.bob)
  assert.equal(readLaunch.status, 200)
  assert.equal(readLaunch.body.content, '{"servers":[]}\n')

  // Read-only git invocations disable repo-local fsmonitor, hooks, and ext protocol.
  const args = buildReadOnlyGitArgs(['status'])
  assert.deepEqual(args, [
    '--no-optional-locks',
    '-c',
    'core.fsmonitor=false',
    '-c',
    'core.hooksPath=/dev/null',
    '-c',
    'protocol.ext.allow=never',
    'status',
  ])
})

test('fs/read, fs/entries, and fs/search block sensitive files and symlinks for non-admins', async (t) => {
  const projDir = tempDir('sa-sensitive-proj-')
  const outsideDir = tempDir('sa-sensitive-outside-')
  mkdirSync(join(projDir, 'secrets'), { recursive: true })
  mkdirSync(outsideDir, { recursive: true })
  writeFileSync(join(projDir, 'readme.txt'), 'safe project readme\n')
  writeFileSync(join(projDir, '.env'), 'TEST_MARKER=sensitive-check-value\n')
  writeFileSync(join(projDir, '.env.local'), 'LOCAL_SECRET=123\n')
  writeFileSync(join(projDir, 'server.key'), '-----BEGIN PRIVATE KEY-----\n')
  writeFileSync(join(projDir, 'id_ed25519'), '-----BEGIN OPENSSH PRIVATE KEY-----\n')
  writeFileSync(join(projDir, 'secrets', 'token.txt'), 'nested-secret\n')
  symlinkSync(join(projDir, '.env'), join(projDir, 'symlink-to-env.txt'))
  writeFileSync(join(outsideDir, 'host-file.txt'), 'outside\n')

  const projects: ProjectConfig[] = [{ name: 'proj', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  // Control check: non-admin can still read normal project files.
  const okRead = await h.call(
    '/api/v1/fs/read',
    { path: join(projDir, 'readme.txt') },
    h.tokens.bob,
  )
  assert.equal(okRead.status, 200)
  assert.equal(okRead.body.content, 'safe project readme\n')

  // Non-admin is blocked from reading sensitive files directly or through symlinks.
  for (const rel of [
    '.env',
    '.env.local',
    'server.key',
    'id_ed25519',
    'symlink-to-env.txt',
    join('secrets', 'token.txt'),
  ]) {
    const res = await h.call('/api/v1/fs/read', { path: join(projDir, rel) }, h.tokens.bob)
    assert.equal(res.status, 403, `expected 403 for ${rel}`)
    assert.equal(res.body.error, 'access to sensitive or credential files is blocked')
    assert.equal(res.body.code, 'SENSITIVE_FILE_BLOCKED')
  }

  // Non-admin fs/entries omits sensitive files, directories, and symlinks to sensitive files.
  const entries = await h.call(
    '/api/v1/fs/entries',
    { path: projDir, showHidden: true },
    h.tokens.bob,
  )
  assert.equal(entries.status, 200)
  assert.deepEqual(
    entries.body.entries.map((e: { name: string }) => e.name),
    ['readme.txt'],
  )

  // Non-admin fs/search omits sensitive files and symlinks to sensitive files.
  const searchAll = await h.call('/api/v1/fs/search', { project: 'proj', query: '' }, h.tokens.bob)
  assert.equal(searchAll.status, 200)
  assert.deepEqual(
    searchAll.body.matches.map((m: { relativePath: string }) => m.relativePath),
    ['readme.txt'],
  )
  const searchEnv = await h.call(
    '/api/v1/fs/search',
    { project: 'proj', query: '.env' },
    h.tokens.bob,
  )
  assert.equal(searchEnv.status, 200)
  assert.deepEqual(searchEnv.body.matches, [])
  const searchLink = await h.call(
    '/api/v1/fs/search',
    { project: 'proj', query: 'symlink' },
    h.tokens.bob,
  )
  assert.equal(searchLink.status, 200)
  assert.deepEqual(searchLink.body.matches, [])

  // Non-admin fs/search does not leak host file existence via 400 vs 403.
  for (const probe of [
    join(outsideDir, 'host-file.txt'),
    outsideDir,
    '/definitely-does-not-exist-sa-search-xyz',
  ]) {
    const res = await h.call('/api/v1/fs/search', { path: probe, query: 'host' }, h.tokens.bob)
    assert.equal(res.status, 403, `expected 403 for out-of-project search path ${probe}`)
    assert.equal(res.body.code, 'CUSTOM_PATH_FORBIDDEN')
  }

  // Admin behavior is preserved for fs/read, fs/entries, and fs/search.
  const adminRead = await h.call('/api/v1/fs/read', { path: join(projDir, '.env') })
  assert.equal(adminRead.status, 200)
  assert.equal(adminRead.body.content, 'TEST_MARKER=sensitive-check-value\n')

  const adminEntries = await h.call('/api/v1/fs/entries', { path: projDir, showHidden: true })
  assert.equal(adminEntries.status, 200)
  const adminEntryNames = adminEntries.body.entries.map((e: { name: string }) => e.name)
  assert.ok(adminEntryNames.includes('.env'))
  assert.ok(adminEntryNames.includes('symlink-to-env.txt'))

  const adminSearch = await h.call('/api/v1/fs/search', { project: 'proj', query: '.env' })
  assert.equal(adminSearch.status, 200)
  assert.ok(
    adminSearch.body.matches.some((m: { relativePath: string }) => m.relativePath === '.env'),
  )
})

test('fs/entries, fs/search, and fs/read allow source files with secret/credential names and secret parent dirs', async (t) => {
  const parentDir = tempDir('sa-secrets-service-')
  const projDir = join(parentDir, 'app')
  const outsideDir = tempDir('sa-outside-403-')
  mkdirSync(join(projDir, 'src', 'auth'), { recursive: true })
  mkdirSync(join(projDir, 'lib'), { recursive: true })
  mkdirSync(join(projDir, 'secrets'), { recursive: true })
  mkdirSync(join(projDir, 'credentials.ts'), { recursive: true })
  mkdirSync(outsideDir, { recursive: true })

  writeFileSync(join(projDir, 'src', 'auth', 'secret_manager.ts'), 'export const mgr = 1\n')
  writeFileSync(join(projDir, 'lib', 'credential_store.dart'), 'class CredentialStore {}\n')
  writeFileSync(join(projDir, 'secrets', 'token.txt'), 'secret-token\n')
  writeFileSync(join(projDir, 'credentials.ts', 'prod.txt'), 'prod-secret\n')
  writeFileSync(join(projDir, 'secrets.sql'), 'INSERT INTO creds VALUES (1);\n')
  writeFileSync(join(projDir, '.env'), 'API_KEY=123\n')
  writeFileSync(join(outsideDir, 'notes.txt'), 'outside\n')

  const projects: ProjectConfig[] = [{ name: 'app', kind: 'local', path: projDir }]
  const h = await clientHub(t, { overrides: { projects } })

  // Non-admin can list the project root and subdirectories despite parent path containing "secrets".
  const rootEntries = await h.call('/api/v1/fs/entries', { path: projDir }, h.tokens.bob)
  assert.equal(rootEntries.status, 200)
  const rootNames = rootEntries.body.entries.map((e: { name: string }) => e.name)
  assert.ok(rootNames.includes('src'))
  assert.ok(rootNames.includes('lib'))
  assert.ok(!rootNames.includes('secrets'))
  assert.ok(!rootNames.includes('credentials.ts'))
  assert.ok(!rootNames.includes('secrets.sql'))

  const authEntries = await h.call(
    '/api/v1/fs/entries',
    { path: join(projDir, 'src', 'auth') },
    h.tokens.bob,
  )
  assert.equal(authEntries.status, 200)
  assert.deepEqual(
    authEntries.body.entries.map((e: { name: string }) => e.name),
    ['secret_manager.ts'],
  )

  // Non-admin can search and read ordinary source files containing "secret" or "credential".
  const searchRes = await h.call('/api/v1/fs/search', { project: 'app', query: '' }, h.tokens.bob)
  assert.equal(searchRes.status, 200)
  const matchedPaths = searchRes.body.matches.map((m: { relativePath: string }) => m.relativePath)
  assert.ok(matchedPaths.includes('src/auth/secret_manager.ts'))
  assert.ok(matchedPaths.includes('lib/credential_store.dart'))
  assert.ok(
    !matchedPaths.some(
      (p: string) =>
        p.includes('token.txt') ||
        p.includes('.env') ||
        p.includes('prod.txt') ||
        p.includes('secrets.sql'),
    ),
  )

  const readSecretTs = await h.call(
    '/api/v1/fs/read',
    { path: join(projDir, 'src', 'auth', 'secret_manager.ts') },
    h.tokens.bob,
  )
  assert.equal(readSecretTs.status, 200)
  assert.equal(readSecretTs.body.content, 'export const mgr = 1\n')

  const readCredDart = await h.call(
    '/api/v1/fs/read',
    { path: join(projDir, 'lib', 'credential_store.dart') },
    h.tokens.bob,
  )
  assert.equal(readCredDart.status, 200)
  assert.equal(readCredDart.body.content, 'class CredentialStore {}\n')

  // Real credential files, sensitive directories with source extensions, SQL dumps, and custom paths return structured 403 codes.
  for (const rel of ['.env', 'credentials.ts/prod.txt', 'secrets.sql']) {
    const blocked = await h.call('/api/v1/fs/read', { path: join(projDir, rel) }, h.tokens.bob)
    assert.equal(blocked.status, 403, `expected 403 for ${rel}`)
    assert.equal(blocked.body.code, 'SENSITIVE_FILE_BLOCKED')
  }

  const blockedOutsideEntries = await h.call(
    '/api/v1/fs/entries',
    { path: outsideDir },
    h.tokens.bob,
  )
  assert.equal(blockedOutsideEntries.status, 403)
  assert.equal(blockedOutsideEntries.body.code, 'CUSTOM_PATH_FORBIDDEN')

  const blockedOutsideRead = await h.call(
    '/api/v1/fs/read',
    { path: join(outsideDir, 'notes.txt') },
    h.tokens.bob,
  )
  assert.equal(blockedOutsideRead.status, 403)
  assert.equal(blockedOutsideRead.body.code, 'CUSTOM_PATH_FORBIDDEN')
})

test('HTTP ask and reply resolve @file mentions with admin sandboxing and honor @role priority', async (t) => {
  const projDir = tempDir('sa-http-mentions-')
  const outsideDir = tempDir('sa-http-outside-')
  mkdirSync(join(projDir, 'src'), { recursive: true })
  mkdirSync(join(projDir, 'docs'), { recursive: true })
  mkdirSync(outsideDir, { recursive: true })
  writeFileSync(join(projDir, 'src', 'bug.ts'), 'export const bug = "timeout";\n')
  writeFileSync(join(projDir, 'docs', 'my spec.md'), '# Spec v1\nRetry 3 times\n')
  writeFileSync(join(projDir, 'followup.txt'), 'FOLLOWUP_HTTP_ATTACHED_BODY\n')
  writeFileSync(join(outsideDir, 'host-secret.txt'), 'SECRET_SHOULD_NOT_LEAK\n')

  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'w-rev',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Coder',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
    {
      name: 'reviewer',
      prompt: 'Reviewer',
      model: {
        provider: { name: 'anthropic', kind: 'approved_saas' },
        modelId: 'claude-sonnet-5-5',
      },
      workers: ['w-rev'],
      collaboration: 'solo',
    },
  ]
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: 'Follow-up complete' }]
      : [{ type: 'report', status: 'waiting', summary: 'Initial review ready' }],
  )
  const dbPath = tempDbPath()
  const projects: ProjectConfig[] = [
    { name: 'api', kind: 'local', path: projDir, ownerRole: 'coder' },
  ]
  const h = await clientHub(t, {
    agent,
    overrides: {
      allowlist: ['alice', 'bob'],
      roles,
      projects,
      settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
      executor: new Runner({
        agents: { 'w-coder': agent, 'w-rev': agent },
        profiles,
        workRoot: dbPath + '.work',
      }),
    },
  })

  // Admin asks targeting @api @reviewer with @file:src/bug.ts and spaced @file:"docs/my spec.md".
  const askRes = await h.call('/api/v1/ask', {
    text: '@api @reviewer 检查 @file:src/bug.ts 和 @file:"docs/my spec.md"',
    requestId: 'http-m-1',
  })
  assert.equal(askRes.status, 200)
  const done1 = await follow(h, askRes.body.triggerId)
  assert.equal(h.hub.tickets().find((x) => x.id === done1.ticketId)?.role, 'reviewer')
  assert.equal(agent.starts.length, 1)
  const ctx1 = JSON.parse(readFileSync(agent.starts[0].contextFile, 'utf8')) as {
    items: { source: string; url: string; title?: string; text: string }[]
  }
  const realBug = realpathSync(join(projDir, 'src', 'bug.ts'))
  const realSpec = realpathSync(join(projDir, 'docs', 'my spec.md'))
  const bugItem = ctx1.items.find((i) => i.source === 'file' && i.title === 'src/bug.ts')
  const specItem = ctx1.items.find((i) => i.source === 'file' && i.title === 'docs/my spec.md')
  assert.equal(bugItem?.url, pathToFileURL(realBug).href)
  assert.match(bugItem?.text ?? '', /Read it directly with your file tools/)
  assert.equal(bugItem?.text.includes('timeout'), false)
  assert.equal(specItem?.url, pathToFileURL(realSpec).href)
  assert.equal(specItem?.text.includes('Retry 3 times'), false)
  assert.equal(agent.starts[0].extraDirs, undefined)

  // Reply with @file resolves relative to the ticket's project workspace and outside host file grants extraDirs for admin.
  const replyRes = await h.call('/api/v1/reply', {
    ticketId: done1.ticketId,
    text: `再看看 @file:followup.txt 和 @file:${join(outsideDir, 'host-secret.txt')}`,
    requestId: 'http-m-2',
  })
  assert.equal(replyRes.status, 200)
  await follow(h, done1.ticketId)
  assert.equal(agent.starts.length, 2)
  const ctx2 = JSON.parse(readFileSync(agent.starts[1].contextFile, 'utf8')) as {
    items: { source: string; url: string; title?: string; text: string }[]
  }
  const realFollowup = realpathSync(join(projDir, 'followup.txt'))
  const realOutside = realpathSync(join(outsideDir, 'host-secret.txt'))
  assert.equal(
    ctx2.items.find((i) => i.source === 'file' && i.title === 'followup.txt')?.url,
    pathToFileURL(realFollowup).href,
  )
  assert.equal(
    ctx2.items.find((i) => i.source === 'file' && i.title === join(outsideDir, 'host-secret.txt'))
      ?.url,
    pathToFileURL(realOutside).href,
  )
  assert.equal(JSON.stringify(ctx2).includes('FOLLOWUP_HTTP_ATTACHED_BODY'), false)
  assert.equal(JSON.stringify(ctx2).includes('SECRET_SHOULD_NOT_LEAK'), false)
  assert.deepEqual(agent.starts[1].extraDirs, [dirname(realOutside)])

  // Non-admin (`bob`) referencing a host path outside configured projects is denied without file:// grant.
  const bobAsk = await h.call(
    '/api/v1/ask',
    { text: `@api 请读 @file:${join(outsideDir, 'host-secret.txt')}`, requestId: 'http-m-bob' },
    h.tokens.bob,
  )
  assert.equal(bobAsk.status, 200)
  await follow(h, bobAsk.body.triggerId)
  const bobCtx = JSON.parse(readFileSync(agent.starts[2].contextFile, 'utf8')) as {
    items: { source: string; url: string; title?: string; text: string }[]
  }
  const bobFileItem = bobCtx.items.find((i) => i.source === 'file')
  assert.ok(bobFileItem)
  assert.equal(bobFileItem?.url.startsWith('file://'), false)
  assert.match(bobFileItem?.text ?? '', /admin permission required/)
  assert.equal(JSON.stringify(bobCtx).includes('SECRET_SHOULD_NOT_LEAK'), false)
  assert.equal(agent.starts[2].extraDirs, undefined)
})

test('reopening a closed GUI role ticket via /api/v1/reopen with replyToId continues on the same ticket and resumes the worker', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Code it.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  ]
  const wCoder = new ScriptedAgent((ctx) => [
    { type: 'text', text: 'working' },
    {
      type: 'report',
      status: 'ready',
      summary: ctx.resumeRef ? 'Extended feature X after reopen' : 'Built feature X',
    },
    { type: 'turn_end' },
  ])
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': wCoder },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      settings: {
        ...DEFAULT_SETTINGS,
        defaultRole: 'coder',
        placement: {
          ...DEFAULT_SETTINGS.placement,
          classes: { 'coder.high': { needs: ['tools:write'] } },
        },
      },
      roles,
    },
  })

  const inst = await h.call('/api/v1/instruct', {
    text: 'build feature X',
    requestId: 'inst-reopen-1',
  })
  assert.equal(inst.status, 200)
  const done1 = await follow(h, inst.body.triggerId)
  assert.equal(done1.phase, 'ended')

  const convo1 = await h.call('/api/v1/conversation', { after: 0 })
  const coderItem1 = (
    convo1.body.items as {
      id: number
      speaker: string
      role?: string
      ticketId?: string
      text: string
    }[]
  ).find((i) => i.speaker === 'role' && i.role === 'coder' && i.ticketId === done1.ticketId)
  assert.ok(coderItem1)

  const reopened = await h.call('/api/v1/reopen', {
    ticketId: done1.ticketId,
    text: 'also add edge case handling',
    requestId: 'ro-gui-1',
    replyToId: coderItem1.id,
  })
  assert.equal(reopened.status, 200, JSON.stringify(reopened.body))
  const done2 = await follow(h, done1.ticketId)

  assert.equal(done2.ticketId, done1.ticketId)
  assert.equal(done2.phase, 'ended')
  assert.equal(h.hub.tickets().length, 1)
  assert.equal(wCoder.starts.length, 2)
  assert.equal(wCoder.starts[1].resumeRef, 'sess-1')

  const msgs = await h.call('/api/v1/messages', { ticketId: done1.ticketId })
  assert.ok(
    msgs.body.inputs.some((inp: { text: string }) =>
      inp.text.includes(`[Replying to #${coderItem1.id} (coder):`),
    ),
  )
  assert.ok(
    msgs.body.inputs.some((inp: { text: string }) =>
      inp.text.includes('also add edge case handling'),
    ),
  )

  const convo2 = await h.call('/api/v1/conversation', { after: convo1.body.cursor })
  const items2 = convo2.body.items as {
    id: number
    speaker: string
    role?: string
    ticketId?: string
    replyToId?: number
    text: string
  }[]
  const roPerson = items2.find(
    (i) => i.speaker === 'person' && i.text === 'also add edge case handling',
  )
  assert.equal(roPerson?.replyToId, coderItem1.id)
  assert.equal(roPerson?.ticketId, done1.ticketId)
  const roCoder = items2.find(
    (i) =>
      i.speaker === 'role' && i.role === 'coder' && i.text === 'Extended feature X after reopen',
  )
  assert.equal(roCoder?.ticketId, done1.ticketId)

  const trace = await h.call('/api/v1/trace', { ref: done1.ticketId })
  const kinds = (trace.body.entries as { kind: string }[]).map((e) => e.kind)
  assert.ok(kinds.indexOf('ticket.ended') >= 0)
  assert.ok(kinds.indexOf('ticket.ended') < kinds.indexOf('ticket.reopened'), kinds.join(' '))
})

test('reopening a GitHub ticket from GUI with replyToId uses a gui thread and preserves quote context', async (t) => {
  const github = new FakeGitHub()
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: 'Checked via GUI quote' }]
      : [
          {
            type: 'report',
            status: 'ready',
            summary: 'Fixed',
            pr: 'https://github.com/acme/app/pull/501',
          },
        ],
  )
  const h = await clientHub(t, {
    agent,
    overrides: {
      sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    },
  })
  // Seed a GUI conversation bubble so replyToId points at a real conversation row.
  const seed = await h.call('/api/v1/instruct', { text: 'unrelated gui task', requestId: 'seed-1' })
  await follow(h, seed.body.triggerId)
  const seedConvo = await h.call('/api/v1/conversation', { after: 0 })
  const quoteId = (seedConvo.body.items as { id: number }[])[0].id

  h.hub.receive(issueComment({ body: '@superagent please fix this', user: 'alice' }))
  await h.hub.drain()
  h.hub.receive(pullClosed({ number: 501, merged: true }))
  await h.hub.drain()
  const ghTicket = h.hub.tickets().find((x) => x.source === 'github')!
  assert.equal(ghTicket.phase, 'ended')

  const reopened = await h.call('/api/v1/reopen', {
    ticketId: ghTicket.id,
    text: 'please re-verify this path',
    requestId: 'ro-gh-gui-1',
    replyToId: quoteId,
  })
  assert.equal(reopened.status, 200, JSON.stringify(reopened.body))
  await h.hub.drain()

  const convoAfter = await h.call('/api/v1/conversation', { after: seedConvo.body.cursor })
  const roPerson = (
    convoAfter.body.items as {
      speaker: string
      ticketId?: string
      replyToId?: number
      text: string
    }[]
  ).find((i) => i.speaker === 'person' && i.text === 'please re-verify this path')
  assert.equal(roPerson?.replyToId, quoteId)
  assert.equal(roPerson?.ticketId, ghTicket.id)
  const msgs = await h.call('/api/v1/messages', { ticketId: ghTicket.id })
  assert.ok(
    msgs.body.inputs.some((inp: { text: string }) => inp.text.includes(`[Replying to #${quoteId}`)),
  )
})

test('closing a collaboration=review ticket mid-review clears in-flight review_cycle so reopen completes cleanly', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'w-rev',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['reviewer.readonly'],
      capabilities: ['tools:readonly'],
    },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Code it.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'review',
    },
    {
      name: 'reviewer',
      prompt: 'Review it.',
      model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
      workers: ['w-rev'],
      collaboration: 'solo',
    },
  ]
  const wCoder = new ScriptedAgent((ctx) => [
    { type: 'text', text: 'working' },
    {
      type: 'report',
      status: 'ready',
      summary: ctx.resumeRef ? 'Updated and wrapped up' : 'Initial implementation',
    },
    { type: 'turn_end' },
  ])
  let revCalls = 0
  let releaseFirstReview!: () => void
  let markFirstReviewStarted!: () => void
  const firstReviewStarted = new Promise<void>((r) => {
    markFirstReviewStarted = r
  })
  const firstReviewCancelled = new Promise<void>((r) => {
    releaseFirstReview = r
  })
  const wRev = {
    kind: 'fake',
    starts: [] as unknown[],
    async start(ctx: unknown) {
      this.starts.push(ctx)
      revCalls++
      const n = revCalls
      return { ref: `rev-sess-${n}`, n }
    },
    async *events(h: { n: number }) {
      if (h.n === 1) {
        markFirstReviewStarted()
        await firstReviewCancelled
        return
      }
      yield { type: 'text' as const, text: 'checking' }
      yield {
        type: 'report' as const,
        status: 'ready' as const,
        verdict: 'approve' as const,
        summary: 'Looks clean',
      }
      yield { type: 'turn_end' as const }
    },
    async cancel() {
      releaseFirstReview()
    },
  }
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': wCoder, 'w-rev': wRev as never },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      settings: {
        ...DEFAULT_SETTINGS,
        defaultRole: 'coder',
        placement: {
          ...DEFAULT_SETTINGS.placement,
          classes: {
            'coder.high': { needs: ['tools:write'] },
            'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['tools:write'] },
          },
        },
        review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
      },
      roles,
    },
  })

  const inst = await h.call('/api/v1/instruct', {
    text: 'ship feature Z',
    requestId: 'inst-midrev-1',
  })
  assert.equal(inst.status, 200)
  await firstReviewStarted
  const ticketId = h.hub.tickets()[0].id

  const closed = await h.call('/api/v1/close', { ticketId, reason: 'stop during review' })
  assert.equal(closed.status, 200)
  await firstReviewCancelled
  assert.equal(h.hub.tickets()[0].phase, 'ended')

  const reopened = await h.call('/api/v1/reopen', {
    ticketId,
    text: 'please continue and finish',
    requestId: 'ro-midrev-1',
  })
  assert.equal(reopened.status, 200, JSON.stringify(reopened.body))
  const settled = await follow(h, ticketId)
  assert.equal(settled.phase, 'ended')
  assert.equal(revCalls, 2)
})

test('/api/v1/archive and /api/v1/unarchive enforce phase/auth rules, settle updates, and reply reopens archived tickets', async (t) => {
  let markStarted!: () => void
  const started = new Promise<void>((r) => {
    markStarted = r
  })
  let releasePending!: () => void
  const runningGate = new Promise<void>((r) => {
    releasePending = r
  })
  const agent = new ScriptedAgent((ctx) => {
    if (ctx.resumeRef) {
      return [{ type: 'report', status: 'ready', summary: 'Resumed from archive' }]
    }
    return [{ type: 'report', status: 'ready', summary: 'Need approval', needsDecision: true }]
  })
  const origEvents = agent.events.bind(agent)
  agent.events = async function* (handle) {
    const hndl = handle as unknown as { n: number }
    if (hndl.n === 3) {
      yield { type: 'text', text: 'working' }
      markStarted()
      await runningGate
      yield { type: 'report', status: 'ready', summary: 'Finished later' }
      yield { type: 'turn_end' }
      return
    }
    yield* origEvents(handle)
  }

  const h = await clientHub(t, { agent })
  const asked = await h.call('/api/v1/ask', { text: 'review this proposal', requestId: 'arch-1' })
  const first = await follow(h, asked.body.triggerId)
  assert.equal(first.phase, 'person/review')

  // Non-owner / non-admin cannot archive or unarchive.
  assert.equal(
    (await h.call('/api/v1/archive', { ticketId: first.ticketId }, h.tokens.bob)).status,
    403,
  )
  // Archiving from person/review implicitly ends and archives.
  const archRes = await h.call('/api/v1/archive', {
    ticketId: first.ticketId,
    reason: 'looks good',
  })
  assert.equal(archRes.status, 200)
  assert.equal((await h.call('/api/v1/archive', { ticketId: first.ticketId })).status, 409)

  const snap = await h.call('/api/v1/updates', { ref: first.ticketId, after: 0, waitMs: 0 })
  assert.equal(snap.body.phase, 'archived')
  assert.equal(snap.body.settled, true)
  assert.equal(snap.body.archived.reason, 'looks good')

  // Unarchive moves back to ended while preserving ended.reason.
  assert.equal(
    (await h.call('/api/v1/unarchive', { ticketId: first.ticketId }, h.tokens.bob)).status,
    403,
  )
  const unarchRes = await h.call('/api/v1/unarchive', { ticketId: first.ticketId })
  assert.equal(unarchRes.status, 200)
  assert.equal((await h.call('/api/v1/unarchive', { ticketId: first.ticketId })).status, 409)
  const afterUnarch = h.hub.tickets().find((x) => x.id === first.ticketId)!
  assert.equal(afterUnarch.phase, 'ended')
  assert.deepEqual(afterUnarch.ended, { reason: 'looks good' })
  assert.equal(afterUnarch.archived, null)

  // Archive again, then reply directly -> auto-reopens and finishes in ended.
  assert.equal((await h.call('/api/v1/archive', { ticketId: first.ticketId })).status, 200)
  const repRes = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: 'follow up after archive',
    requestId: 'arch-rep-1',
  })
  assert.equal(repRes.status, 200)
  const afterRep = await follow(h, first.ticketId)
  assert.equal(afterRep.phase, 'ended')
  assert.match(afterRep.messages.at(-1), /Resumed from archive/)
  assert.equal(h.hub.tickets().find((x) => x.id === first.ticketId)?.archived, null)

  // Cannot archive an in-progress (working) ticket.
  const runAsk = await h.call('/api/v1/ask', {
    text: 'still running task',
    requestId: 'arch-run-1',
  })
  await started
  const runTicketId = (await h.call('/api/v1/why', { ref: runAsk.body.triggerId })).body.ticketId
  assert.equal((await h.call('/api/v1/archive', { ticketId: runTicketId })).status, 409)
  releasePending()
  await follow(h, runTicketId)
})

test('/api/v1/updates settles with eval_failed outcome, reason, and detail when mainSession.route fails permanently', async (t) => {
  const failingMainSession = {
    async route(): Promise<never> {
      throw Object.assign(new Error('main session failed (model_error): 429 quota exceeded'), {
        transient: false,
        reason: 'model_error',
        detail: '429 quota exceeded',
      })
    },
  }
  const h = await clientHub(t, { overrides: { mainSession: failingMainSession } })
  const asked = await h.call('/api/v1/instruct', { text: 'fix picker', requestId: 'fail-upd-1' })
  assert.equal(asked.status, 200)
  assert.equal(asked.body.disposition, 'queued')

  const settled = await follow(h, asked.body.triggerId)
  assert.equal(settled.settled, true)
  assert.equal(settled.ticketId, undefined)
  assert.equal(settled.outcome, 'eval_failed')
  assert.equal(settled.reason, 'model_error')
  assert.match(settled.detail ?? '', /429 quota exceeded/)
})

test('/api/v1/conversation supports limit tail loading and backward before pagination', async (t) => {
  const h = await clientHub(t)
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  for (let i = 1; i <= 12; i++) {
    appendConversation(db, () => 1000 + i, {
      speaker: i % 2 === 1 ? 'person' : 'router',
      author: i % 2 === 1 ? 'alice' : 'router',
      text: `msg-${i}`,
    })
  }

  // Initial tail load (latest n = 5, oldest-first).
  const tail = await h.call('/api/v1/conversation', { after: 0, limit: 5 })
  assert.equal(tail.status, 200)
  assert.equal(tail.body.hasMore, true)
  assert.equal(tail.body.remainingOlder, 7)
  assert.equal(tail.body.cursor, 12)
  assert.deepEqual(
    tail.body.items.map((x: { id: number; text: string }) => [x.id, x.text]),
    [
      [8, 'msg-8'],
      [9, 'msg-9'],
      [10, 'msg-10'],
      [11, 'msg-11'],
      [12, 'msg-12'],
    ],
  )

  // Backward page 1 (before: 8, limit: 4 -> items 4..7).
  const page1 = await h.call('/api/v1/conversation', { before: 8, limit: 4 })
  assert.equal(page1.status, 200)
  assert.equal(page1.body.hasMore, true)
  assert.equal(page1.body.remainingOlder, 3)
  assert.deepEqual(
    page1.body.items.map((x: { id: number; text: string }) => [x.id, x.text]),
    [
      [4, 'msg-4'],
      [5, 'msg-5'],
      [6, 'msg-6'],
      [7, 'msg-7'],
    ],
  )

  // Backward page 2 via GET query params (before: 4, limit: 4 -> items 1..3, hasMore: false).
  const getRes = await fetch(`${h.url}/api/v1/conversation?before=4&limit=4`, {
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(getRes.status, 200)
  const page2 = await getRes.json()
  assert.equal(page2.hasMore, false)
  assert.equal(page2.remainingOlder, 0)
  assert.deepEqual(
    page2.items.map((x: { id: number; text: string }) => [x.id, x.text]),
    [
      [1, 'msg-1'],
      [2, 'msg-2'],
      [3, 'msg-3'],
    ],
  )

  // Boundary & validation checks.
  const emptyBefore = await h.call('/api/v1/conversation', { before: 1, limit: 4 })
  assert.equal(emptyBefore.status, 200)
  assert.deepEqual(emptyBefore.body.items, [])
  assert.equal(emptyBefore.body.hasMore, false)
  assert.equal(emptyBefore.body.remainingOlder, 0)

  assert.equal((await h.call('/api/v1/conversation', { before: -1, limit: 4 })).status, 400)
  assert.equal((await h.call('/api/v1/conversation', { before: 5, limit: 0 })).status, 400)
})

test('POST /api/v1/stop halts an active ticket into person/answer without ending it and clears stopped on reply', async (t) => {
  let releaseRun!: () => void
  const held = new Promise<void>((r) => (releaseRun = r))
  let markStarted!: () => void
  const started = new Promise<void>((r) => (markStarted = r))
  const cancelledIds: string[] = []
  let cancelCalls = 0
  let events!: ExecutorEvents
  const executor: Executor = {
    attach(ev) {
      events = ev
    },
    launch(spec: AssignmentSpec) {
      events.started(spec.assignmentId, `sess-${spec.assignmentId}`)
      events.accepted(spec.assignmentId)
      markStarted()
    },
    async cancel(assignmentId: string) {
      cancelledIds.push(assignmentId)
      cancelCalls++
      releaseRun()
    },
    busy: () => false,
    async idle() {},
    async close() {},
  }
  const h = await clientHub(t, { overrides: { executor } })
  const asked = await h.call('/api/v1/instruct', {
    text: 'Refactor payment processor',
    requestId: 'stop-1',
  })
  assert.equal(asked.status, 200)
  await started
  const ticketId = (await h.call('/api/v1/why', { ref: asked.body.triggerId })).body
    .ticketId as string
  assert.ok(ticketId)

  // Non-owner non-admin cannot stop someone else's ticket.
  assert.equal((await h.call('/api/v1/stop', { ticketId }, h.tokens.bob)).status, 403)
  assert.equal((await h.call('/api/v1/stop', { ticketId: 'T-missing' })).status, 404)
  assert.equal((await h.call('/api/v1/stop', {})).status, 400)

  const stopped = await h.call('/api/v1/stop', { ticketId, reason: 'wrong direction' })
  assert.equal(stopped.status, 200)
  assert.equal(stopped.body.phase, 'person/answer')
  assert.equal(stopped.body.status, 'stopped')
  await held
  await h.hub.drain()

  const view = h.hub.ticket(ticketId)
  assert.equal(view?.phase, 'person/answer')
  assert.equal(view?.statusReason, 'stopped')
  assert.equal(view?.ended, null)
  assert.ok(cancelCalls >= 1)
  assert.ok(cancelledIds.length >= 1)

  // Replying resumes work and clears `statusReason: 'stopped'`.
  let markSecondStarted!: () => void
  const secondStarted = new Promise<void>((r) => (markSecondStarted = r))
  executor.launch = (spec: AssignmentSpec) => {
    events.started(spec.assignmentId, `sess-${spec.assignmentId}`)
    events.accepted(spec.assignmentId)
    markSecondStarted()
    events.report(spec.assignmentId, { status: 'ready', summary: 'Resumed and finished' })
    events.ended(spec.assignmentId, { reason: 'turn_end' })
  }
  const rep = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Try approach B instead',
    requestId: 'stop-reply-1',
  })
  assert.equal(rep.status, 200)
  await secondStarted
  const done = await follow(h, ticketId)
  assert.equal(done.phase, 'ended')
  assert.equal(h.hub.ticket(ticketId)?.statusReason, undefined)

  // Cannot stop an already ended ticket.
  assert.equal((await h.call('/api/v1/stop', { ticketId })).status, 409)
})

test('failEval and roleUnplaced surface visible failure/blocked bubbles in conversation, and triggerId prevents mis-attribution', async (t) => {
  const failingMainSession = {
    async route(): Promise<never> {
      throw Object.assign(new Error('rate limited'), {
        transient: false,
        reason: 'model_error',
        detail: '429',
      })
    },
  }
  const h = await clientHub(t, { overrides: { mainSession: failingMainSession } })
  // Seed an old ticket whose prompt text matches a later failed prompt ("continue").
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    'T-old12345',
    'old',
    JSON.stringify({ strength: 'explicit', basis: 'addressed', initiator: 'alice' }),
    JSON.stringify({ source: 'gui', thread: 'gui:main' }),
    JSON.stringify({
      capability: 'general',
      dataClass: 'public',
      initiator: 'alice',
      source: 'gui',
    }),
    100,
  )
  db.prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)').run(
    'T-old12345',
    null,
    JSON.stringify({ source: 'gui', author: 'alice', url: 'superagent://old', text: 'continue' }),
  )

  const asked = await h.call('/api/v1/instruct', { text: 'continue', requestId: 'fail-conv-1' })
  assert.equal(asked.status, 200)
  await follow(h, asked.body.triggerId)

  const convo = await h.call('/api/v1/conversation', { after: 0 })
  assert.equal(convo.status, 200)
  const items = convo.body.items as {
    speaker: string
    text: string
    ticketId?: string
    status?: string
    triggerId?: string
  }[]
  const personContinue = items.find((i) => i.speaker === 'person' && i.text === 'continue')
  assert.ok(personContinue)
  assert.equal(personContinue.triggerId, asked.body.triggerId)
  // Must NOT mis-attribute to T-old12345 just because the text matches!
  assert.equal(personContinue.ticketId, undefined)
  const failedBubble = items.find(
    (i) =>
      i.speaker === 'router' &&
      i.status === 'failed' &&
      i.text.includes('模型服务异常') &&
      !i.text.includes('model_error'),
  )
  assert.ok(failedBubble)
  assert.equal(failedBubble.triggerId, asked.body.triggerId)
})

test('human ignore and stop routing decisions append router dropped bubbles with triggerId in conversation', async (t) => {
  let nextDecision: { decision: 'ignore' | 'stop'; note: string } = {
    decision: 'ignore',
    note: 'not actionable',
  }
  const scriptedMainSession = {
    async route(candidates: { triggerId: string }[]) {
      return candidates.map((c) => ({ triggerId: c.triggerId, ...nextDecision }))
    },
  }
  const h = await clientHub(t, { overrides: { mainSession: scriptedMainSession } })

  const ignoredAsk = await h.call('/api/v1/instruct', {
    text: 'just saying hi',
    requestId: 'drop-conv-ignore',
  })
  assert.equal(ignoredAsk.status, 200)
  await follow(h, ignoredAsk.body.triggerId)

  nextDecision = { decision: 'stop', note: 'superseded by user' }
  const stoppedAsk = await h.call('/api/v1/instruct', {
    text: 'never mind',
    requestId: 'drop-conv-stop',
  })
  assert.equal(stoppedAsk.status, 200)
  await follow(h, stoppedAsk.body.triggerId)

  const convo = await h.call('/api/v1/conversation', { after: 0 })
  assert.equal(convo.status, 200)
  const items = convo.body.items as {
    speaker: string
    text: string
    status?: string
    triggerId?: string
  }[]
  const ignoredBubble = items.find(
    (i) => i.speaker === 'router' && i.triggerId === ignoredAsk.body.triggerId,
  )
  assert.ok(ignoredBubble)
  assert.equal(ignoredBubble.status, 'dropped')
  assert.match(ignoredBubble.text, /not actionable/)

  const stoppedBubble = items.find(
    (i) => i.speaker === 'router' && i.triggerId === stoppedAsk.body.triggerId,
  )
  assert.ok(stoppedBubble)
  assert.equal(stoppedBubble.status, 'dropped')
  assert.match(stoppedBubble.text, /superseded by user/)
})

test('new ticket gets a synchronous cleaned title before async runTitle and /api/v1/ws pushes hub.changed', async (t) => {
  const h = await clientHub(t)
  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(h.tokens.alice)}`,
  )
  await new Promise<void>((r, j) => {
    ws.onopen = () => r()
    ws.onerror = j
  })
  t.after(() => ws.close())

  const pushed: { event?: string; kind?: string; ticketId?: string }[] = []
  ws.addEventListener('message', (ev) => {
    const parsed = JSON.parse(String(ev.data))
    if (parsed.event === 'hub.changed') pushed.push(parsed)
  })

  const asked = await h.call('/api/v1/instruct', {
    text: '@web fix login redirect bug\nmore details',
    requestId: 'title-ws-1',
  })
  assert.equal(asked.status, 200)
  await follow(h, asked.body.triggerId)

  const ticketsRes = await h.call('/api/v1/tickets', {})
  assert.equal(ticketsRes.status, 200)
  const created = ticketsRes.body.tickets[0]
  assert.equal(created.title, 'fix login redirect bug')
  assert.ok(h.hub.ticket(created.id)?.title === 'fix login redirect bug')
  assert.ok(pushed.some((p) => p.event === 'hub.changed' && p.ticketId === created.id))
})

test('a role ticket dispatched by the Router pushes ticket-scoped hub.changed while it is still in flight', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  // Hold the dispatch card: the ticket stays in flight (no role report) for the whole assertion.
  const held: string[] = []
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': new ScriptedAgent(() => []) },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      roles: [
        {
          name: 'coder',
          prompt: 'Code.',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['w-coder'],
          collaboration: 'solo',
        },
      ],
      roleSessions: { send: async (card) => void held.push(card.ticketId) },
    },
  })
  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(h.tokens.alice)}`,
  )
  await new Promise<void>((r, j) => {
    ws.onopen = () => r()
    ws.onerror = j
  })
  t.after(() => ws.close())
  const pushed: { event?: string; kind?: string; ticketId?: string; to?: string }[] = []
  ws.addEventListener('message', (ev) => {
    const parsed = JSON.parse(String(ev.data))
    if (parsed.event === 'hub.changed') pushed.push(parsed)
  })

  const asked = await h.call('/api/v1/instruct', {
    text: '@coder diagnose the dynamic island',
    requestId: 'role-ticket-push-1',
  })
  assert.equal(asked.status, 200)

  // The Router dispatched a role ticket and the main conversation stays silent until the
  // role reports: the ticket list is a client cache, so the ticket's own changes must push.
  let created: { id: string; phase: string } | undefined
  const deadline = Date.now() + 5000
  while (Date.now() < deadline) {
    const res = await h.call('/api/v1/tickets', {})
    created = (res.body.tickets as { id: string; phase: string }[])[0]
    if (created && held.length > 0) break
    await new Promise((r) => setTimeout(r, 20))
  }
  assert.ok(created, 'expected a dispatched ticket')
  assert.match(created.phase, /^working/, 'the held role run keeps the ticket in progress')
  assert.ok(
    pushed.some((p) => p.ticketId === created.id),
    `expected a ticket-scoped hub.changed for ${created.id}, got ${JSON.stringify(pushed)}`,
  )
  // The dispatch itself is announced in the main conversation as a card carrying ticketId, so a
  // client can follow the run (live phase + activity) long before the role reports.
  const convo = await h.call('/api/v1/conversation', { after: 0, to: 'main' })
  const card = (
    convo.body.items as {
      speaker: string
      ticketId?: string
      taskCard?: { event: string; phase: string }
    }[]
  ).find((i) => i.ticketId === created!.id && i.taskCard?.event === 'dispatched')
  assert.ok(card, 'the dispatch must be announced in the main conversation')
  assert.equal(card!.speaker, 'router')
  assert.equal(card!.taskCard?.event, 'dispatched')
  assert.match(card!.taskCard!.phase, /^working/)
})

test('Phase 2: unified reply across GitHub/idle/ended, auto requestId, GET routes, JSON 405, and 400 validation', async (t) => {
  const github = new FakeGitHub()
  const h = await clientHub(t, {
    overrides: {
      sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    },
  })

  // Auto-generated requestId on ask/instruct when omitted; bad requestId returns 400.
  const badReq = await h.call('/api/v1/ask', { text: 'hello', requestId: 'bad id with spaces' })
  assert.equal(badReq.status, 400)
  const autoAsk = await h.call('/api/v1/instruct', { text: 'auto req id test' })
  assert.equal(autoAsk.status, 200)
  assert.equal(autoAsk.body.disposition, 'queued')
  assert.match(autoAsk.body.triggerId, /^gui:instruct:[0-9a-f-]+$/)
  const firstDone = await follow(h, autoAsk.body.triggerId)
  // Wait for assignment.ended (written on runner exit) to flush before checking usage.
  for (let i = 0; i < 50; i++) {
    await h.hub.drain()
    if (h.hub.usage().tickets.length > 0) break
    await new Promise((r) => setTimeout(r, 10))
  }

  // Missing required params return 400 instead of 404 on "undefined".
  assert.equal((await h.call('/api/v1/close', {})).status, 400)
  assert.equal((await h.call('/api/v1/why', {})).status, 400)
  assert.equal((await h.call('/api/v1/run', {})).status, 400)

  // GET routes work across read endpoints and unsupported methods return JSON 405.
  const getTickets = await fetch(`${h.url}/api/v1/tickets`, {
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(getTickets.status, 200)
  const getUsage = await fetch(`${h.url}/api/v1/usage`, {
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(getUsage.status, 200)
  const usageJson = await getUsage.json()
  assert.equal(usageJson.tickets[0].title, 'auto req id test')
  const methodNotAllowed = await fetch(`${h.url}/api/v1/close`, {
    method: 'GET',
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(methodNotAllowed.status, 405)
  assert.equal((await methodNotAllowed.json()).error, 'method not allowed')

  // GitHub ticket: messages falls back to outbox replies, and unified reply works directly on it!
  h.hub.receive(issueComment({ issue: 901, body: '@superagent fix github bug' }))
  await h.hub.drain()
  const ghTicket = h.hub.tickets().find((x) => x.source === 'github')!
  assert.ok(ghTicket)
  const ghMsgs = await h.call('/api/v1/messages', { ticketId: ghTicket.id })
  assert.equal(ghMsgs.status, 200)
  assert.ok(ghMsgs.body.messages.length >= 1)

  const ghReply = await h.call('/api/v1/reply', {
    ticketId: ghTicket.id,
    text: 'follow up from gui',
  })
  assert.equal(ghReply.status, 200)
  await follow(h, ghTicket.id)

  // Archive directly from `idle` is allowed (e.g. a waiting ticket parked or idle).
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    'T-idle1234',
    'idle-one',
    JSON.stringify({ strength: 'explicit', basis: 'addressed', initiator: 'alice' }),
    JSON.stringify({ source: 'gui', thread: 'gui:main' }),
    JSON.stringify({
      capability: 'general',
      dataClass: 'public',
      initiator: 'alice',
      source: 'gui',
    }),
    100,
  )
  db.prepare(
    'INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
  ).run('A-idle1234', 'T-idle1234', 'ended', 'work', 'p', '[]', 1, 100)
  assert.equal(h.hub.ticket('T-idle1234')?.phase, 'idle')
  const archIdle = await h.call('/api/v1/archive', { ticketId: 'T-idle1234' })
  assert.equal(archIdle.status, 200)
  assert.equal(h.hub.ticket('T-idle1234')?.phase, 'archived')
  assert.equal(firstDone.phase, 'ended')
})

test('Phase 2: users/add duplicate guard, decision-log update/delete, role delete open-ticket guard, and health retry/dismiss', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Code.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'm1' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  ]
  const catalog = {
    providers: [
      {
        id: 'anthropic',
        name: 'Anthropic',
        local: false,
        models: [{ id: 'm1', name: 'M1', contextWindow: 200_000 }],
      },
    ],
    defaultModel: { provider: 'anthropic', modelId: 'm1' },
  }
  const h = await clientHub(t, {
    overrides: {
      roles,
      projects: [
        { name: 'app', kind: 'local', path: '/tmp/nonexistent-phase2-dir', ownerRole: 'coder' },
      ],
      modelCatalog: catalog,
      executor: new Runner({
        agents: { 'w-coder': hPlaceholderAgent() },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
    },
  })

  // users/add refuses duplicate login unless rotate: true.
  const dup = await h.call('/api/v1/users/add', { login: 'bob' })
  assert.equal(dup.status, 409)
  const rotated = await h.call('/api/v1/users/add', { login: 'bob', rotate: true })
  assert.equal(rotated.status, 200)
  assert.ok(rotated.body.token)

  // /api/v1/models and /api/v1/roles expose modelCatalog; roles/save defaults missing model/workers/collaboration and rejects unknown models.
  const modelsRes = await h.call('/api/v1/models', {})
  assert.equal(modelsRes.status, 200)
  assert.equal(modelsRes.body.defaultModel.modelId, 'm1')
  assert.equal(modelsRes.body.providers[0].models[0].contextWindow, 200_000)
  const roleDefault = await h.call('/api/v1/roles/save', {
    role: { name: 'helper', prompt: 'Help.' },
  })
  assert.equal(roleDefault.status, 200)
  assert.equal(
    roleDefault.body.roles.find((r: { name: string }) => r.name === 'helper')?.model.modelId,
    'm1',
  )
  const roleBadModel = await h.call('/api/v1/roles/save', {
    role: {
      name: 'bad',
      prompt: 'Bad.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'nope' },
    },
  })
  assert.equal(roleBadModel.status, 400)

  // projects/save auto-infers kind from gitUrl/path and warns on missing local dir.
  const projSaved = await h.call('/api/v1/projects/save', {
    project: { name: 'missing-dir', path: '/tmp/definitely-missing-phase2-xyz' },
  })
  assert.equal(projSaved.status, 200)
  assert.equal(
    projSaved.body.projects.find((p: { name: string }) => p.name === 'missing-dir')?.kind,
    'local',
  )
  assert.ok(projSaved.body.warnings?.length >= 1)

  // decision-log update & delete.
  const addedDec = await h.call('/api/v1/decision-log/add', {
    kind: 'decided',
    topic: 'cache',
    quote: 'Use LRU',
  })
  assert.equal(addedDec.status, 200)
  const decId = addedDec.body.entry.id
  const updatedDec = await h.call('/api/v1/decision-log/update', {
    id: decId,
    kind: 'wont_do',
    quote: 'No global cache',
    scope: 'app',
  })
  assert.equal(updatedDec.status, 200)
  assert.equal(updatedDec.body.entry.kind, 'wont_do')
  assert.equal(updatedDec.body.entry.scope, 'app')
  const deletedDec = await h.call('/api/v1/decision-log/delete', { id: decId })
  assert.equal(deletedDec.status, 200)
  assert.equal((await h.call('/api/v1/decision-log', {})).body.entries.length, 0)

  // Role deletion blocked when open ticket references it unless force: true; force returns clearedProjectOwners.
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    'T-roleopen1',
    'open-role',
    JSON.stringify({ strength: 'explicit', basis: 'addressed', initiator: 'alice' }),
    JSON.stringify({ source: 'gui', thread: 'gui:main' }),
    JSON.stringify({
      capability: 'general',
      dataClass: 'public',
      initiator: 'alice',
      source: 'gui',
      role: 'coder',
    }),
    100,
  )
  const blockedRoleDel = await h.call('/api/v1/roles/save', { delete: 'coder' })
  assert.equal(blockedRoleDel.status, 409)
  const forcedRoleDel = await h.call('/api/v1/roles/save', { delete: 'coder', force: true })
  assert.equal(forcedRoleDel.status, 200)
  assert.deepEqual(forcedRoleDel.body.clearedProjectOwners, ['app'])

  // Health retry & dismiss clear gave-up items.
  const effId = Number(
    db
      .prepare(
        'INSERT INTO effect (kind, payload, next_at, done, last_error) VALUES (?, ?, ?, -1, ?)',
      )
      .run('title', JSON.stringify({ ticketId: 'T-roleopen1' }), 100, 'boom').lastInsertRowid,
  )
  const stBefore = await h.call('/api/v1/status', {})
  assert.equal(stBefore.body.code, 2)
  assert.equal(
    stBefore.body.items.find((i: { kind: string }) => i.kind === 'effect_gave_up')?.id,
    effId,
  )
  const dismissed = await h.call('/api/v1/health/dismiss', { kind: 'effect', id: effId })
  assert.equal(dismissed.status, 200)
  const stAfter = await h.call('/api/v1/status', {})
  assert.equal(stAfter.body.code, 0)
})

function hPlaceholderAgent() {
  return new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
}

test('Phase 2: relative @file auto-infers unique project, returns fileWarnings, and fs/search returns 404 for unknown project', async (t) => {
  const dirA = tempDir('sa-p2-a-')
  const dirB = tempDir('sa-p2-b-')
  mkdirSync(join(dirA, 'src'), { recursive: true })
  writeFileSync(join(dirA, 'src', 'only-in-a.ts'), 'export const a = 1\n')
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const h = await clientHub(t, {
    agent,
    overrides: {
      projects: [
        { name: 'proj-a', kind: 'local', path: dirA },
        { name: 'proj-b', kind: 'local', path: dirB },
      ],
    },
  })

  // Relative file without @project resolves when unique across local projects.
  const okAsk = await h.call('/api/v1/instruct', { text: 'check @file:src/only-in-a.ts' })
  assert.equal(okAsk.status, 200)
  assert.equal(okAsk.body.fileWarnings, undefined)
  await follow(h, okAsk.body.triggerId)
  const ctx = JSON.parse(readFileSync(agent.starts[0].contextFile, 'utf8')) as {
    items: { source: string; url: string }[]
  }
  assert.ok(ctx.items.some((i) => i.source === 'file' && i.url.startsWith('file://')))

  // Missing attached file returns immediate fileWarnings on submit.
  const warnAsk = await h.call('/api/v1/instruct', { text: '@proj-a check @file:src/missing.ts' })
  assert.equal(warnAsk.status, 200)
  assert.ok(warnAsk.body.fileWarnings?.some((w: string) => w.includes('src/missing.ts')))
  await follow(h, warnAsk.body.triggerId)

  // fs/search with unknown project returns 404.
  const badSearch = await h.call('/api/v1/fs/search', { project: 'nope', query: 'a' })
  assert.equal(badSearch.status, 404)
})

test('profiles and profiles/save create, edit, rename, validate, and delete local profiles and sync roles', async (t) => {
  const initialProfiles: ProfileInfo[] = [
    {
      id: 'w-base',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'w-rev',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['reviewer.readonly'],
      capabilities: ['tools:readonly'],
    },
  ]
  const runner = new Runner({
    agents: {
      'w-base': new ScriptedAgent(() => []),
      'w-rev': new ScriptedAgent(() => []),
    },
    profiles: initialProfiles,
    workRoot: tempDbPath() + '.work',
  })
  const persistedProfiles: ProfileInfo[][] = []
  const persistedRoles: RoleConfig[][] = []
  const h = await clientHub(t, {
    overrides: {
      executor: runner,
      settings: {
        ...DEFAULT_SETTINGS,
        placement: {
          ...DEFAULT_SETTINGS.placement,
          classes: {
            'coder.high': { needs: ['tools:write'] },
            'reviewer.readonly': { needs: ['tools:readonly'], forbid: ['tools:write'] },
          },
        },
        review: { role: 'reviewer', capability: 'reviewer.readonly', maxRounds: 2 },
      },
      roles: [
        {
          name: 'reviewer',
          prompt: 'Review it.',
          model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
          workers: ['w-rev'],
          collaboration: 'solo',
        },
      ],
      onProfilesChanged: (next) => persistedProfiles.push(next),
      onRolesChanged: (next) => persistedRoles.push(next),
    },
  })

  // Any authenticated user can list profiles.
  const listed = await h.call('/api/v1/profiles', {}, h.tokens.bob)
  assert.equal(listed.status, 200)
  assert.deepEqual(
    listed.body.profiles.map((p: { id: string }) => p.id),
    ['w-base', 'w-rev'],
  )
  assert.deepEqual(listed.body.capabilityClasses, ['coder.high', 'reviewer.readonly'])

  // Non-admin cannot modify profiles.
  const denied = await h.call(
    '/api/v1/profiles/save',
    {
      profile: {
        id: 'w-coder',
        agent: 'claude_code',
        provider: { name: 'anthropic', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
      },
    },
    h.tokens.bob,
  )
  assert.equal(denied.status, 403)

  // Validation errors return 400.
  const badAgent = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'bad',
      agent: 'bogus',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
    },
  })
  assert.equal(badAgent.status, 400)
  assert.match(badAgent.body.error, /agent must be claude_code, codex or pi/)

  const missingCap = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'no-write',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
    },
  })
  assert.equal(missingCap.status, 400)
  assert.match(missingCap.body.error, /does not satisfy coder\.high/)

  const badEffort = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'claude-off',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write', 'network:git'],
      effort: 'off',
    },
  })
  assert.equal(badEffort.status, 400)
  assert.match(badEffort.body.error, /effort must be one of/)

  // Admin creates a new profile; Runner and Hub state update immediately.
  const added = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      model: 'opus',
      effort: 'high',
      satisfies: ['coder.high'],
      capabilities: ['tools:write', 'network:git'],
      args: ['--permission-mode', 'bypassPermissions'],
    },
  })
  assert.equal(added.status, 200)
  assert.deepEqual(
    added.body.profiles.map((p: { id: string }) => p.id),
    ['w-base', 'w-rev', 'w-coder'],
  )
  assert.equal(added.body.profiles[2].model, 'opus')
  assert.equal(added.body.profiles[2].effort, 'high')
  assert.deepEqual(added.body.profiles[2].args, ['--permission-mode', 'bypassPermissions'])
  assert.equal(persistedProfiles.length, 1)
  assert.ok(runner.agents['w-coder'])

  // Conflicting typed permissionMode and --permission-mode in args is rejected.
  const conflictingPerm = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'w-conflict',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      permissionMode: 'acceptEdits',
      satisfies: ['coder.high'],
      args: ['--permission-mode', 'bypassPermissions'],
    },
  })
  assert.equal(conflictingPerm.status, 400)
  assert.match(conflictingPerm.body.error, /conflicts with --permission-mode/)

  // --dangerously-skip-permissions in args is rejected alongside typed permissionMode.
  const dangerousArgPerm = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'w-danger-arg',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      permissionMode: 'acceptEdits',
      satisfies: ['coder.high'],
      args: ['--dangerously-skip-permissions'],
    },
  })
  assert.equal(dangerousArgPerm.status, 400)
  assert.match(dangerousArgPerm.body.error, /--dangerously-skip-permissions/)

  // Typed sandboxPolicy persists and round-trips through profiles/save.
  const codexSaved = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'w-codex',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      sandboxPolicy: 'workspace-write',
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  })
  assert.equal(codexSaved.status, 200)
  assert.equal(
    codexSaved.body.profiles.find((p: { id: string }) => p.id === 'w-codex')?.sandboxPolicy,
    'workspace-write',
  )
  // Clean up w-codex so subsequent profile list assertions remain unchanged.
  const codexDeleted = await h.call('/api/v1/profiles/save', { delete: 'w-codex' })
  assert.equal(codexDeleted.status, 200)

  // A newly added profile is immediately bindable in roles/save without restarting the Hub.
  const roleCreated = await h.call('/api/v1/roles/save', {
    role: {
      name: 'coder',
      prompt: 'Code cleanly.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      thinkingLevel: 'xhigh',
      workers: ['w-coder'],
      collaboration: 'review',
    },
  })
  assert.equal(roleCreated.status, 200)
  assert.equal(
    roleCreated.body.roles.find((r: { name: string }) => r.name === 'coder')?.thinkingLevel,
    'xhigh',
  )

  // Renaming a profile automatically updates referencing roles and persists both.
  const renamed = await h.call('/api/v1/profiles/save', {
    renameFrom: 'w-coder',
    profile: {
      id: 'claude-opus',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      model: 'opus',
      satisfies: ['coder.high'],
      capabilities: ['tools:write', 'network:git'],
    },
  })
  assert.equal(renamed.status, 200)
  assert.deepEqual(
    renamed.body.profiles.map((p: { id: string }) => p.id),
    ['w-base', 'w-rev', 'claude-opus'],
  )
  assert.deepEqual(renamed.body.roles.find((r: { name: string }) => r.name === 'coder')?.workers, [
    'claude-opus',
  ])
  assert.ok(
    persistedRoles.at(-1)?.some((r) => r.name === 'coder' && r.workers.includes('claude-opus')),
  )

  // Deleting a profile still referenced by a role returns 409.
  const blockedDel = await h.call('/api/v1/profiles/save', { delete: 'claude-opus' })
  assert.equal(blockedDel.status, 409)
  assert.match(blockedDel.body.error, /referenced by role\(s\) coder/)

  // After removing the role reference, deleting succeeds; deleting missing returns 404.
  await h.call('/api/v1/roles/save', { delete: 'coder' })
  const deleted = await h.call('/api/v1/profiles/save', { delete: 'claude-opus' })
  assert.equal(deleted.status, 200)
  assert.deepEqual(
    deleted.body.profiles.map((p: { id: string }) => p.id),
    ['w-base', 'w-rev'],
  )
  const missingDel = await h.call('/api/v1/profiles/save', { delete: 'ghost' })
  assert.equal(missingDel.status, 404)
})

test('profiles API masks env secrets on read and preserves unchanged masked entries on save', async (t) => {
  const persistedProfiles: ProfileInfo[][] = []
  let activeProfiles: ProfileInfo[] = [
    {
      id: 'w-base',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const executor: Executor = {
    get profiles() {
      return activeProfiles
    },
    updateProfiles(next) {
      activeProfiles = next
    },
    attach() {},
    launch() {},
    cancel() {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
  const h = await clientHub(t, {
    overrides: {
      executor,
      onProfilesChanged: (next) => persistedProfiles.push(next),
    },
  })

  const saved = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'claude-guarded',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      maxConcurrent: 2,
      maxCostUsd: 5,
      maxTurns: 40,
      env: {
        ANTHROPIC_BASE_URL: 'https://gateway.internal/v1',
        ANTHROPIC_API_KEY: 'sk-ant-super-secret-value',
      },
    },
  })
  assert.equal(saved.status, 200)
  const savedRespProfile = saved.body.profiles.find(
    (p: { id: string }) => p.id === 'claude-guarded',
  )
  assert.equal(savedRespProfile.maxConcurrent, 2)
  assert.equal(savedRespProfile.maxCostUsd, 5)
  assert.equal(savedRespProfile.maxTurns, 40)
  // API response must mask stored env values.
  assert.deepEqual(savedRespProfile.env, {
    ANTHROPIC_BASE_URL: '••••••••',
    ANTHROPIC_API_KEY: '••••••••',
  })
  assert.ok(!JSON.stringify(saved.body).includes('sk-ant-super-secret-value'))

  // GET /profiles and /roles also mask env values.
  const listed = await h.call('/api/v1/profiles', {})
  assert.equal(listed.status, 200)
  assert.ok(!JSON.stringify(listed.body).includes('sk-ant-super-secret-value'))
  const listedRoles = await h.call('/api/v1/roles', {})
  assert.equal(listedRoles.status, 200)
  assert.ok(!JSON.stringify(listedRoles.body).includes('sk-ant-super-secret-value'))

  // Stored profile in executor & persisted callback holds real secret values.
  const storedBefore = persistedProfiles.at(-1)?.find((p) => p.id === 'claude-guarded')
  assert.equal(storedBefore?.env?.ANTHROPIC_API_KEY, 'sk-ant-super-secret-value')
  assert.equal(storedBefore?.env?.ANTHROPIC_BASE_URL, 'https://gateway.internal/v1')

  // Round-trip save keeping ANTHROPIC_API_KEY masked, updating ANTHROPIC_BASE_URL, and changing maxTurns.
  const updated = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'claude-guarded',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      maxConcurrent: 3,
      maxCostUsd: 5,
      maxTurns: 50,
      env: {
        ANTHROPIC_BASE_URL: 'https://gateway2.internal/v1',
        ANTHROPIC_API_KEY: '••••••••',
      },
    },
  })
  assert.equal(updated.status, 200)
  const storedAfter = persistedProfiles.at(-1)?.find((p) => p.id === 'claude-guarded')
  assert.equal(storedAfter?.maxConcurrent, 3)
  assert.equal(storedAfter?.maxTurns, 50)
  assert.equal(storedAfter?.env?.ANTHROPIC_BASE_URL, 'https://gateway2.internal/v1')
  assert.equal(storedAfter?.env?.ANTHROPIC_API_KEY, 'sk-ant-super-secret-value')

  // Rejects masked placeholder for a brand-new env key without an existing saved value.
  const badMask = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'claude-guarded',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      env: {
        BRAND_NEW_SECRET: '••••••••',
      },
    },
  })
  assert.equal(badMask.status, 400)
  assert.match(badMask.body.error, /masked placeholder/)

  // Rejects conflicting CLI budget flags in args.
  const badConflict = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'claude-guarded',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      maxCostUsd: 5,
      args: ['--max-budget-usd', '99'],
    },
  })
  assert.equal(badConflict.status, 400)
  assert.match(badConflict.body.error, /conflicts with --max-budget-usd/)

  // Rejects reserved SA_*, inherited session vars, and loader/runtime injection vars.
  for (const blocked of [
    'SA_TOKEN',
    'CLAUDECODE',
    'LD_PRELOAD',
    'DYLD_INSERT_LIBRARIES',
    'NODE_OPTIONS',
  ]) {
    const badEnv = await h.call('/api/v1/profiles/save', {
      profile: {
        id: 'claude-guarded',
        agent: 'claude_code',
        provider: { name: 'anthropic', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
        env: { [blocked]: 'injected' },
      },
    })
    assert.equal(badEnv.status, 400)
    assert.match(badEnv.body.error, /reserved prefix SA_|restricted/)
  }

  // renameFrom preserves masked env secrets from the original profile id.
  const renamed = await h.call('/api/v1/profiles/save', {
    renameFrom: 'claude-guarded',
    profile: {
      id: 'claude-guarded-renamed',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      maxConcurrent: 3,
      maxCostUsd: 5,
      maxTurns: 50,
      env: {
        ANTHROPIC_API_KEY: '••••••••',
      },
    },
  })
  assert.equal(renamed.status, 200)
  const storedRenamed = persistedProfiles.at(-1)?.find((p) => p.id === 'claude-guarded-renamed')
  assert.equal(storedRenamed?.env?.ANTHROPIC_API_KEY, 'sk-ant-super-secret-value')
  assert.equal(storedRenamed?.env?.ANTHROPIC_BASE_URL, undefined)

  // Clearing all env keys removes env from persisted profile.
  const cleared = await h.call('/api/v1/profiles/save', {
    profile: {
      id: 'claude-guarded-renamed',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      env: {},
    },
  })
  assert.equal(cleared.status, 200)
  const storedCleared = persistedProfiles.at(-1)?.find((p) => p.id === 'claude-guarded-renamed')
  assert.equal(storedCleared?.env, undefined)
})

test('main-session and main-session/save read and hot-switch main session model with validation', async (t) => {
  // ExplicitAcceptSession does not support main-session model switching.
  const plainHub = await clientHub(t)
  const plainInfo = await plainHub.call('/api/v1/main-session', {})
  assert.equal(plainInfo.status, 200)
  assert.deepEqual(plainInfo.body, { model: null, configurable: false })
  const plainSave = await plainHub.call('/api/v1/main-session/save', {
    model: { provider: 'anthropic', modelId: 'claude-sonnet-5-5' },
  })
  assert.equal(plainSave.status, 501)

  // Configurable MainSession + modelCatalog validates, hot-switches, and notifies persistence callback.
  let activeModel: MainSessionModel = { provider: 'local-gateway', modelId: 'claude-sonnet-5-5' }
  const persisted: MainSessionModel[] = []
  const mainSession: MainSession = {
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    getModel() {
      return { ...activeModel }
    },
    async setModel(next) {
      activeModel = { ...next }
    },
  }
  const h = await clientHub(t, {
    overrides: {
      mainSession,
      onMainSessionModelChanged: (m) => persisted.push(m),
      modelCatalog: {
        providers: [
          {
            id: 'local-gateway',
            name: 'local-gateway',
            local: true,
            models: [
              { id: 'claude-sonnet-5-5', name: 'claude-sonnet-5-5' },
              { id: 'gemini-3-pro', name: 'gemini-3-pro' },
            ],
          },
          {
            id: 'anthropic',
            name: 'anthropic',
            local: false,
            models: [{ id: 'claude-opus-5-5', name: 'claude-opus-5-5' }],
          },
        ],
        defaultModel: { provider: 'local-gateway', modelId: 'claude-sonnet-5-5' },
      },
    },
  })

  const initial = await h.call('/api/v1/main-session', {}, h.tokens.bob)
  assert.equal(initial.status, 200)
  assert.equal(initial.body.configurable, true)
  assert.deepEqual(initial.body.model, { provider: 'local-gateway', modelId: 'claude-sonnet-5-5' })
  assert.equal(initial.body.models.providers.length, 2)

  // Non-admin cannot change main session model.
  const denied = await h.call(
    '/api/v1/main-session/save',
    { model: { provider: 'local-gateway', modelId: 'gemini-3-pro' } },
    h.tokens.bob,
  )
  assert.equal(denied.status, 403)

  // Unknown model is rejected with 400.
  const badModel = await h.call('/api/v1/main-session/save', {
    model: { provider: 'local-gateway', modelId: 'does-not-exist' },
  })
  assert.equal(badModel.status, 400)
  assert.match(badModel.body.error, /unknown model local-gateway\/does-not-exist/)

  // Admin can switch via object or shorthand string, including thinkingLevel.
  const badThinking = await h.call('/api/v1/main-session/save', {
    model: { provider: 'local-gateway', modelId: 'gemini-3-pro' },
    thinkingLevel: 'ultra',
  })
  assert.equal(badThinking.status, 400)
  assert.match(badThinking.body.error, /thinkingLevel must be one of/)

  const switched = await h.call('/api/v1/main-session/save', {
    model: { provider: 'local-gateway', modelId: 'gemini-3-pro' },
    thinkingLevel: 'high',
  })
  assert.equal(switched.status, 200)
  assert.deepEqual(switched.body, {
    model: { provider: 'local-gateway', modelId: 'gemini-3-pro', thinkingLevel: 'high' },
    configurable: true,
  })
  assert.deepEqual(h.hub.getMainSessionModel(), {
    provider: 'local-gateway',
    modelId: 'gemini-3-pro',
    thinkingLevel: 'high',
  })

  const shorthand = await h.call('/api/v1/main-session/save', {
    model: 'anthropic/claude-opus-5-5',
  })
  assert.equal(shorthand.status, 200)
  assert.deepEqual(shorthand.body.model, { provider: 'anthropic', modelId: 'claude-opus-5-5' })
  assert.deepEqual(persisted, [
    { provider: 'local-gateway', modelId: 'gemini-3-pro', thinkingLevel: 'high' },
    { provider: 'anthropic', modelId: 'claude-opus-5-5' },
  ])
})

test('conversation records recipient `to` on replies and filters by `to: main` vs `to: ticketId`', async (t) => {
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'waiting', summary: 'Which mode?' },
    { type: 'turn_end' },
  ])
  const h = await clientHub(t, {
    overrides: { executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }) },
  })

  const asked = await h.call('/api/v1/instruct', { text: 'start task', requestId: 'echo-ask-1' })
  assert.equal(asked.status, 200)
  const first = await follow(h, asked.body.triggerId)
  assert.equal(first.phase, 'person/answer')

  const convoMain1 = await h.call('/api/v1/conversation', { after: 0, to: 'main' })
  assert.equal(
    (convoMain1.body.items as { text: string }[]).some((i) => i.text === 'start task'),
    true,
  )

  // Direct reply to ticket records `to: ticketId`, delivered to ticket, filtered out of `to: 'main'`.
  const quietReply = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: 'direct worker follow-up',
    requestId: 'echo-quiet-1',
    to: first.ticketId,
  })
  assert.equal(quietReply.status, 200)
  await follow(h, first.ticketId)

  const msgsAfterQuiet = await h.call('/api/v1/messages', { ticketId: first.ticketId })
  assert.ok(
    msgsAfterQuiet.body.inputs.some((i: { text: string }) => i.text === 'direct worker follow-up'),
  )
  const convoMainAfterQuiet = await h.call('/api/v1/conversation', {
    after: convoMain1.body.cursor,
    to: 'main',
  })
  assert.equal(
    (convoMainAfterQuiet.body.items as { speaker: string; text: string }[]).filter(
      (i) => i.speaker === 'person',
    ).length,
    0,
  )

  const convoTicket = await h.call('/api/v1/conversation', { after: 0, to: first.ticketId })
  assert.deepEqual(
    (convoTicket.body.items as { text: string; to?: string }[]).map((i) => [i.text, i.to]),
    [['direct worker follow-up', first.ticketId]],
  )

  // Close ticket, then reopen omitting `to` without `replyToId` -> defaults to `to: ticketId`.
  const closed = await h.call('/api/v1/close', { ticketId: first.ticketId })
  assert.equal(closed.status, 200)
  const quietReopen = await h.call('/api/v1/reopen', {
    ticketId: first.ticketId,
    text: 'direct worker reopen',
    requestId: 'echo-quiet-2',
  })
  assert.equal(quietReopen.status, 200)
  await follow(h, first.ticketId)

  const msgsAfterReopen = await h.call('/api/v1/messages', { ticketId: first.ticketId })
  assert.ok(
    msgsAfterReopen.body.inputs.some((i: { text: string }) => i.text === 'direct worker reopen'),
  )
  const convoMainAll = await h.call('/api/v1/conversation', { after: 0, to: 'main' })
  assert.equal(
    (convoMainAll.body.items as { text: string }[]).some(
      (i) => i.text === 'direct worker follow-up' || i.text === 'direct worker reopen',
    ),
    false,
  )

  // Reply from Main Session (`to: 'main'`) is included in `to: 'main'` and advances cursor cleanly.
  const mainReply = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: 'main session reply',
    requestId: 'echo-loud-1',
    to: 'main',
  })
  assert.equal(mainReply.status, 200)
  const convoMainFinal = await h.call('/api/v1/conversation', {
    after: convoMain1.body.cursor,
    to: 'main',
  })
  assert.deepEqual(
    (convoMainFinal.body.items as { speaker: string; text: string; to?: string }[])
      .filter((i) => i.speaker === 'person')
      .map((i) => [i.text, i.to]),
    [['main session reply', 'main']],
  )
  assert.equal(convoMainFinal.body.cursor > convoMain1.body.cursor, true)

  // Unfiltered conversation query retains all messages (including direct-to-ticket ones).
  const convoAll = await h.call('/api/v1/conversation', { after: 0 })
  assert.equal(
    (convoAll.body.items as { text: string }[]).some((i) => i.text === 'direct worker follow-up'),
    true,
  )
})

test('Eta Phase 1 (E1–E3): /api/v1/run analysis, /api/v1/roles defaultRole, statusDetail/canRetry, and /api/v1/retry', async (t) => {
  let runs = 0
  const agent = new ScriptedAgent(() => {
    runs++
    if (runs === 1) {
      return [
        { type: 'text', text: 'working before stop' },
        { type: 'report', status: 'failed', summary: 'synthetic gateway error' },
      ]
    }
    return [
      { type: 'text', text: 'retried and succeeded' },
      { type: 'report', status: 'ready', summary: 'All fixed on retry.' },
    ]
  })
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'Code.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'm1' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  ]
  const workRoot = tempDir('sa-eta-p1-')
  const h = await clientHub(t, {
    overrides: {
      settings: {
        defaultClass: 'coder.high',
        defaultRole: 'coder',
        placement: {
          classes: { 'coder.high': { needs: ['tools:write'] } },
          dataClasses: {
            levels: ['personal', 'company'],
            providers: { personal: ['any'], company: ['approved_saas'] },
          },
          approvedSaas: ['anthropic'],
        },
        sources: {},
      },
      roles,
      executor: new Runner({ agents: { 'w-coder': agent }, profiles, workRoot }),
    },
  })

  // E2: /api/v1/roles exposes defaultRole.
  const rolesRes = await h.call('/api/v1/roles', {})
  assert.equal(rolesRes.status, 200)
  assert.equal(rolesRes.body.defaultRole, 'coder')

  // E1 + E3: submit a ticket whose first run fails -> inspect statusDetail, canRetry, /api/v1/run analysis, and retry.
  const askRes = await h.call('/api/v1/ask', { text: 'fix flaky build', requestId: 'eta-p1-1' })
  assert.equal(askRes.status, 200)
  await h.hub.drain()
  const ticket = h.hub.tickets()[0]
  assert.ok(ticket)
  assert.equal(ticket.phase, 'person/failed')
  assert.equal(ticket.canRetry, true)

  // E1: /api/v1/run includes `analysis` alongside `files`.
  const endedEntry = h.hub.trace(ticket.id).entries.find((e) => e.kind === 'assignment.ended')
  assert.ok(endedEntry?.assignmentId)
  const runRes = await h.call('/api/v1/run', { assignmentId: endedEntry!.assignmentId })
  assert.equal(runRes.status, 200)
  assert.ok(runRes.body.analysis)
  assert.equal(typeof runRes.body.analysis.timingBreakdown.totalMs, 'number')

  // E3: non-owner non-admin cannot retry (403); unknown ticket returns 404.
  const forbidden = await h.call('/api/v1/retry', { ticketId: ticket.id }, h.tokens.bob)
  assert.equal(forbidden.status, 403)
  const missing = await h.call('/api/v1/retry', { ticketId: 'T-doesnotexist' })
  assert.equal(missing.status, 404)

  // E3: owner retries -> journal records `ticket.retried`, second run succeeds and ends ticket.
  const retried = await h.call('/api/v1/retry', { ticketId: ticket.id })
  assert.equal(retried.status, 200)
  assert.equal(retried.body.status, 'retried')
  await h.hub.drain()

  const after = h.hub.ticket(ticket.id)!
  assert.equal(after.phase, 'ended')
  assert.equal(after.canRetry, undefined)
  assert.ok(h.hub.trace(ticket.id).entries.some((e) => e.kind === 'ticket.retried'))

  // Retrying an ended ticket returns 409.
  const endedRetry = await h.call('/api/v1/retry', { ticketId: ticket.id })
  assert.equal(endedRetry.status, 409)
})

test('Eta Phase 2 (E5 & E6): /api/v1/context, /api/v1/deliverables, and /api/v1/settings permissions and payloads', async (t) => {
  const agent = new ScriptedAgent(() => [
    { type: 'session', ref: 'sess-e56' },
    {
      type: 'report',
      status: 'ready',
      summary: 'Built export feature',
      deliverable: {
        title: 'CSV Export Guide',
        body: '## Summary\nAdded streaming CSV export.',
        links: ['https://example.com/docs/csv'],
      },
      pr: 'https://github.com/acme/app/pull/42',
    },
    { type: 'turn_end' },
  ])
  const mainSession: MainSession = {
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    getModel() {
      return { provider: 'local-gateway', modelId: 'deepseek-v4-flash' }
    },
  }
  const h = await clientHub(t, {
    agent,
    overrides: {
      mainSession,
      modelCatalog: {
        providers: [
          {
            id: 'local-gateway',
            name: 'local-gateway',
            local: true,
            models: [
              {
                id: 'deepseek-v4-flash',
                name: 'DeepSeek V4.1 Flash',
                contextWindow: 1_048_576,
              },
            ],
          },
        ],
        defaultModel: { provider: 'local-gateway', modelId: 'deepseek-v4-flash' },
      },
    },
  })

  const secretBody = 'UNTRUSTED_USER_SECRET_TEXT_9911'
  const askRes = await h.call('/api/v1/ask', { text: secretBody, requestId: 'eta-p2-1' })
  assert.equal(askRes.status, 200)
  await h.hub.drain()
  const ticket = h.hub.tickets()[0]
  assert.ok(ticket)

  // E5: /api/v1/context for main session and ticket (never leaks untrusted text into prompt sections).
  const mainCtx = await h.call('/api/v1/context', { target: 'main' })
  assert.equal(mainCtx.status, 200)
  assert.equal(mainCtx.body.context.target, 'main')
  assert.equal(mainCtx.body.context.contextWindow, 1_048_576)
  assert.ok(mainCtx.body.context.stable.sections.length >= 3)
  assert.ok(!JSON.stringify(mainCtx.body.context).includes(secretBody))

  const ticketCtx = await h.call('/api/v1/context', { target: ticket.id })
  assert.equal(ticketCtx.status, 200)
  assert.equal(ticketCtx.body.context.target, ticket.id)
  assert.ok(ticketCtx.body.context.stable.totalTokens > 0)
  assert.ok(!JSON.stringify(ticketCtx.body.context).includes(secretBody))

  // Permission & 404 checks for /api/v1/context.
  const forbiddenCtx = await h.call('/api/v1/context', { target: ticket.id }, h.tokens.bob)
  assert.equal(forbiddenCtx.status, 403)
  const missingCtx = await h.call('/api/v1/context', { target: 'T-missing' })
  assert.equal(missingCtx.status, 404)

  // E6: /api/v1/deliverables aggregates deliverable + PR.
  const delivRes = await h.call('/api/v1/deliverables', { ticketId: ticket.id })
  assert.equal(delivRes.status, 200)
  assert.equal(delivRes.body.deliverables.length, 1)
  assert.equal(delivRes.body.deliverables[0].title, 'CSV Export Guide')
  assert.equal(delivRes.body.deliverables[0].pr, 'https://github.com/acme/app/pull/42')
  assert.deepEqual(delivRes.body.deliverables[0].links, ['https://example.com/docs/csv'])

  // E6: /api/v1/settings & admin-only /api/v1/settings/save.
  const settingsRes = await h.call('/api/v1/settings', {})
  assert.equal(settingsRes.status, 200)
  assert.equal(settingsRes.body.autoArchiveDays, 7)

  const bobSave = await h.call('/api/v1/settings/save', { autoArchiveDays: 14 }, h.tokens.bob)
  assert.equal(bobSave.status, 403)

  const adminSave = await h.call('/api/v1/settings/save', { autoArchiveDays: 14 })
  assert.equal(adminSave.status, 200)
  assert.equal(adminSave.body.autoArchiveDays, 14)
  assert.equal(h.hub.getAutoArchiveDays(), 14)
})

// A 1x1 red PNG (magic bytes + content), generated once for image-attachment tests.
const PNG_1PX =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='

test('instruct with pasted images: stored on disk, returned in conversation, and in worker context', async (t) => {
  const h = await clientHub(t)
  const inst = await h.call('/api/v1/instruct', {
    text: 'what does this screenshot show',
    requestId: 'img-1',
    images: [{ data: PNG_1PX, mimeType: 'image/png' }],
  })
  assert.equal(inst.status, 200)
  const done = await follow(h, inst.body.triggerId)

  // The conversation stream carries base64 images on the person bubble, without the host path.
  const convo = await h.call('/api/v1/conversation', { after: 0 })
  const person = (
    convo.body.items as {
      speaker: string
      images?: { data: string; mimeType: string; bytes: number; path?: string }[]
    }[]
  ).find((i) => i.speaker === 'person')
  assert.ok(person?.images?.length)
  assert.equal(person!.images![0].mimeType, 'image/png')
  assert.equal(person!.images![0].data, PNG_1PX)
  assert.ok(!('path' in person!.images![0]))

  // The ticket view surfaces images on inputs too.
  const msgs = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  const withImage = (msgs.body.inputs as { images?: unknown[] }[]).find((inp) => inp.images?.length)
  assert.ok(withImage)

  // The stored copy exists next to the hub db, and the worker context references its path.
  const attachmentsDir = join(dirname(h.dbPath), 'attachments')
  const savedPath = join(attachmentsDir, 'img-1', 'img-1-0.png')
  assert.equal(readFileSync(savedPath).toString('base64'), PNG_1PX)
  const trace = await h.call('/api/v1/trace', { ref: done.ticketId })
  const launchEntry = (trace.body.entries as { kind: string; assignmentId?: string }[]).find(
    (e) => e.kind === 'assignment.created' && e.assignmentId,
  )
  assert.ok(launchEntry)
  const run = await h.call('/api/v1/run', { assignmentId: launchEntry!.assignmentId })
  assert.equal(run.status, 200)
  const archiveDir = run.body.data?.archive as string
  const ctx = JSON.parse(readFileSync(join(archiveDir, 'context.json'), 'utf8')) as
    | { items?: { url?: string; text?: string }[] }
    | { url?: string; text?: string }[]
  const items = Array.isArray(ctx)
    ? ctx
    : ((ctx as { items?: { url?: string; text?: string }[] }).items ?? [])
  const imageItem = items.find((i) => typeof i.url === 'string' && i.url.endsWith('img-1-0.png'))
  assert.ok(
    imageItem,
    `worker context references the stored image: ${JSON.stringify(items.map((i) => i.url))}`,
  )
})

test('image attachments are validated: bad base64, wrong mime, too many, and image-only messages', async (t) => {
  const h = await clientHub(t)
  const bad = await h.call('/api/v1/instruct', {
    text: 'x',
    requestId: 'img-bad-1',
    images: [{ data: 'not base64!!!', mimeType: 'image/png' }],
  })
  assert.equal(bad.status, 400)

  const html = Buffer.from('<html>hi</html>').toString('base64')
  const wrongType = await h.call('/api/v1/instruct', {
    text: 'x',
    requestId: 'img-bad-2',
    images: [{ data: html, mimeType: 'image/png' }],
  })
  assert.equal(wrongType.status, 400)
  assert.match(wrongType.body.error, /unsupported image type/)

  const mismatched = await h.call('/api/v1/instruct', {
    text: 'x',
    requestId: 'img-bad-3',
    images: [{ data: PNG_1PX, mimeType: 'image/jpeg' }],
  })
  assert.equal(mismatched.status, 400)
  assert.match(mismatched.body.error, /mime type does not match/)

  const tooMany = await h.call('/api/v1/instruct', {
    text: 'x',
    requestId: 'img-bad-4',
    images: Array.from({ length: 7 }, () => ({ data: PNG_1PX, mimeType: 'image/png' })),
  })
  assert.equal(tooMany.status, 400)
  assert.match(tooMany.body.error, /at most/)

  // An image-only message (empty text) is accepted.
  const imageOnly = await h.call('/api/v1/instruct', {
    text: '',
    requestId: 'img-only-1',
    images: [{ data: PNG_1PX, mimeType: 'image/png' }],
  })
  assert.equal(imageOnly.status, 200)
  await follow(h, imageOnly.body.triggerId)
  const convo = await h.call('/api/v1/conversation', { after: 0 })
  const person = (convo.body.items as { speaker: string; text: string; images?: unknown[] }[]).find(
    (i) => i.speaker === 'person' && i.text === '' && i.images?.length,
  )
  assert.ok(person, 'image-only message appears as a person conversation item')
})

test('resolveRequestId and POST /api/v1/ask reject dot-segment requestIds without writing outside attachmentsDir', async (t) => {
  assert.deepEqual(resolveRequestId('.'), { ok: false, error: 'bad request id' })
  assert.deepEqual(resolveRequestId('..'), { ok: false, error: 'bad request id' })
  assert.deepEqual(resolveRequestId('req.v1'), { ok: true, value: 'req.v1' })

  const h = await clientHub(t)
  const hubDir = dirname(h.dbPath)
  const attachmentsDir = join(hubDir, 'attachments')

  for (const badId of ['.', '..']) {
    const res = await h.call('/api/v1/ask', {
      text: 'canary image test',
      requestId: badId,
      images: [{ data: PNG_1PX, mimeType: 'image/png' }],
    })
    assert.equal(res.status, 400, `expected 400 for requestId=${JSON.stringify(badId)}`)
    assert.equal(res.body.error, 'bad request id')
    assert.equal(existsSync(join(hubDir, `${badId}-0.png`)), false)
  }

  assert.deepEqual(
    readdirSync(hubDir).filter((name) => name.endsWith('.png')),
    [],
    'no image files may be written to the hub data directory',
  )
  assert.equal(
    existsSync(attachmentsDir),
    false,
    'rejected requests must not create attachmentsDir',
  )

  const valid = await h.call('/api/v1/ask', {
    text: 'valid dotted id',
    requestId: 'req.v1',
    images: [{ data: PNG_1PX, mimeType: 'image/png' }],
  })
  assert.equal(valid.status, 200)
  assert.equal(existsSync(join(attachmentsDir, 'req.v1', 'req.v1-0.png')), true)
})

test('Eta Phase 3 (E7): /api/v1/cron list, save, run-now, delete, and admin guard', async (t) => {
  const h = await clientHub(t)
  const bobToken = h.hub.users.add('bob', { admin: false })

  // Initial list is empty and readable by non-admin.
  const initRes = await h.call('/api/v1/cron', {}, bobToken)
  assert.equal(initRes.status, 200)
  assert.deepEqual(initRes.body.jobs, [])
  assert.equal(initRes.body.configurable, true)

  // Non-admin cannot save, run-now, or delete.
  const denied = await h.call(
    '/api/v1/cron/save',
    { job: { job: 'daily', at: ['09:00'], prompt: 'hi' } },
    bobToken,
  )
  assert.equal(denied.status, 403)

  // Admin saves a cron job with 5-field expression.
  const saved = await h.call('/api/v1/cron/save', {
    job: {
      job: 'weekday-check',
      enabled: true,
      prompt: 'Check CI status',
      cron: '0 9 * * 1-5',
      timezone: 'UTC',
    },
  })
  assert.equal(saved.status, 200)
  assert.equal((saved.body.jobs as unknown[]).length, 1)
  assert.equal((saved.body.jobs as { nextRuns: number[] }[])[0].nextRuns.length, 5)

  // Admin triggers run-now.
  const runNow = await h.call('/api/v1/cron/run-now', { job: 'weekday-check' })
  assert.equal(runNow.status, 200)
  assert.match(String(runNow.body.triggerId), /^cron:weekday-check:manual:/)

  // Admin deletes the job.
  const deleted = await h.call('/api/v1/cron/delete', { job: 'weekday-check' })
  assert.equal(deleted.status, 200)
  assert.deepEqual(deleted.body.jobs, [])
})

test('Eta Phase 3 (E8): /api/v1/skills, skills/file traversal guard, skills/reload, and runtimes/probe', async (t) => {
  const { chmodSync, mkdtempSync, rmSync } = await import('node:fs')
  const { tmpdir } = await import('node:os')
  const root = mkdtempSync(join(tmpdir(), 'sa-api-e8-'))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const skillDir = join(root, 'demo-skill')
  mkdirSync(skillDir, { recursive: true })
  writeFileSync(
    join(skillDir, 'SKILL.md'),
    '---\nname: demo\ndescription: Demo skill\n---\n# Demo\nHello\n',
  )

  const fakeBin = join(root, 'fake-claude')
  writeFileSync(fakeBin, '#!/bin/sh\necho "3.0.1 (Claude Code)"\n')
  chmodSync(fakeBin, 0o755)

  const { discoverLocalSkills } = await import('../../src/adapters/runner/runtime.ts')
  const runner = new Runner({
    agent: new ScriptedAgent(() => []),
    workRoot: join(root, 'work'),
    localSkills: await discoverLocalSkills([{ path: skillDir, bind: 'always' }]),
    localSkillConfigs: [{ path: skillDir, bind: 'always' }],
    runtimeBins: {
      claude_code: fakeBin,
      codex: join(root, 'missing-codex'),
      pi: join(root, 'missing-pi'),
    },
  })
  const h = await clientHub(t, { overrides: { executor: runner } })
  const bobToken = h.hub.users.add('bob', { admin: false })

  // Non-admin can list and read valid skill files.
  const listRes = await h.call('/api/v1/skills', {}, bobToken)
  assert.equal(listRes.status, 200)
  assert.equal((listRes.body.skills as { name: string }[])[0].name, 'local/demo-skill')

  const fileRes = await h.call(
    '/api/v1/skills/file',
    { name: 'local/demo-skill', path: 'SKILL.md' },
    bobToken,
  )
  assert.equal(fileRes.status, 200)
  assert.match(String((fileRes.body.file as { content: string }).content), /# Demo/)

  // Path traversal is rejected with 400.
  const badPath = await h.call(
    '/api/v1/skills/file',
    { name: 'local/demo-skill', path: '../secret.txt' },
    bobToken,
  )
  assert.equal(badPath.status, 400)

  // Non-admin cannot reload skills or probe runtimes.
  assert.equal((await h.call('/api/v1/skills/reload', {}, bobToken)).status, 403)
  assert.equal((await h.call('/api/v1/runtimes/probe', {}, bobToken)).status, 403)

  // Admin can reload skills and probe runtimes.
  const reloadRes = await h.call('/api/v1/skills/reload', {})
  assert.equal(reloadRes.status, 200)
  assert.equal((reloadRes.body.skills as unknown[]).length, 1)

  const probeRes = await h.call('/api/v1/runtimes/probe', {})
  assert.equal(probeRes.status, 200)
  const runtimes = probeRes.body.runtimes as {
    agent: string
    available: boolean
    version?: string
  }[]
  assert.equal(runtimes.find((r) => r.agent === 'claude_code')?.version, '3.0.1')
})

test('Eta Phase 3 (E9): instruct with startMode/dependsOn, /api/v1/tickets/deps cycle check, and /api/v1/tickets/start', async (t) => {
  const h = await clientHub(t)

  // Invalid startMode or unknown dependsOn rejected with 400.
  assert.equal(
    (
      await h.call('/api/v1/instruct', {
        text: 'Bad mode',
        requestId: 'e9-bad1',
        startMode: 'later',
      })
    ).status,
    400,
  )
  assert.equal(
    (
      await h.call('/api/v1/instruct', {
        text: 'Bad dep',
        requestId: 'e9-bad2',
        dependsOn: ['T-missing'],
      })
    ).status,
    400,
  )

  // Create ticket A in backlog.
  const resA = await h.call('/api/v1/instruct', {
    text: 'API Task A',
    requestId: 'e9-a',
    startMode: 'backlog',
  })
  assert.equal(resA.status, 200)
  await h.hub.drain()
  const tA = h.hub.tickets().find((x) => x.title === 'API Task A')!
  assert.equal(tA.phase, 'idle')
  assert.equal(tA.statusReason, 'backlog')

  // Create ticket B depending on A.
  const resB = await h.call('/api/v1/instruct', {
    text: 'API Task B',
    requestId: 'e9-b',
    dependsOn: [tA.id],
  })
  assert.equal(resB.status, 200)
  await h.hub.drain()
  const tB = h.hub.tickets().find((x) => x.title === 'API Task B')!
  assert.equal(tB.phase, 'idle')
  assert.equal(tB.statusReason, 'waiting_deps')
  assert.deepEqual(tB.dependsOn, [tA.id])

  // Updating A to depend on B is rejected as a cycle (400).
  const cyc = await h.call('/api/v1/tickets/deps', { ticketId: tA.id, dependsOn: [tB.id] })
  assert.equal(cyc.status, 400)
  assert.match(String(cyc.body.error), /circular/i)

  // Starting A via /api/v1/tickets/start runs A and automatically unlocks B.
  const started = await h.call('/api/v1/tickets/start', { ticketId: tA.id })
  assert.equal(started.status, 200)
  assert.equal(started.body.started, true)
  await h.hub.drain()

  const list = await h.call('/api/v1/tickets', {})
  assert.equal(list.status, 200)
  const tickets = list.body.tickets as {
    id: string
    phase: string
    blocks?: string[]
    dependsOn?: string[]
  }[]
  assert.equal(tickets.find((x) => x.id === tA.id)?.phase, 'ended')
  assert.equal(tickets.find((x) => x.id === tB.id)?.phase, 'ended')
  assert.deepEqual(tickets.find((x) => x.id === tA.id)?.blocks, [tB.id])
})

test('E9 ownership: non-admin cannot reference another user ticket in dependsOn via tickets/deps, instruct, or ask', async (t) => {
  const h = await clientHub(t, { overrides: { allowlist: ['alice', 'bob'] } })

  // Admin alice creates a private ticket in backlog; non-admin bob creates his own backlog ticket.
  const adminRes = await h.call('/api/v1/instruct', {
    text: 'Admin private ticket',
    requestId: 'idor-admin-1',
    startMode: 'backlog',
  })
  assert.equal(adminRes.status, 200)
  const bobRes = await h.call(
    '/api/v1/instruct',
    {
      text: 'Bob own ticket',
      requestId: 'idor-bob-1',
      startMode: 'backlog',
    },
    h.tokens.bob,
  )
  assert.equal(bobRes.status, 200)
  await h.hub.drain()

  const adminTicket = h.hub.tickets().find((x) => x.title === 'Admin private ticket')!
  const bobTicket = h.hub.tickets().find((x) => x.title === 'Bob own ticket')!
  assert.ok(adminTicket && bobTicket)

  // Non-admin bob attempting to depend on admin's ticket via /api/v1/tickets/deps gets 400
  // with the exact same error shape as a nonexistent ticket ID (no existence oracle).
  const depsCross = await h.call(
    '/api/v1/tickets/deps',
    { ticketId: bobTicket.id, dependsOn: [adminTicket.id] },
    h.tokens.bob,
  )
  const depsMissing = await h.call(
    '/api/v1/tickets/deps',
    { ticketId: bobTicket.id, dependsOn: ['T-nonexistent-999999'] },
    h.tokens.bob,
  )
  assert.equal(depsCross.status, 400)
  assert.equal(depsCross.body.error, `unknown dependency ticket ${adminTicket.id}`)
  assert.equal(depsMissing.status, 400)
  assert.equal(depsMissing.body.error, 'unknown dependency ticket T-nonexistent-999999')
  assert.deepEqual(Object.keys(depsCross.body).sort(), Object.keys(depsMissing.body).sort())

  // Non-admin bob attempting to depend on admin's ticket via /api/v1/instruct or /api/v1/ask gets 400.
  const instructCross = await h.call(
    '/api/v1/instruct',
    {
      text: 'Bob dependent task',
      requestId: 'idor-bob-instruct',
      dependsOn: [adminTicket.id],
    },
    h.tokens.bob,
  )
  assert.equal(instructCross.status, 400)
  assert.equal(instructCross.body.error, `unknown dependency ticket ${adminTicket.id}`)

  const askCross = await h.call(
    '/api/v1/ask',
    {
      text: 'Bob dependent ask',
      requestId: 'idor-bob-ask',
      dependsOn: [adminTicket.id],
    },
    h.tokens.bob,
  )
  assert.equal(askCross.status, 400)
  assert.equal(askCross.body.error, `unknown dependency ticket ${adminTicket.id}`)

  // Non-admin bob can still depend on his own ticket via instruct, ask, and tickets/deps.
  const bobOwnInstruct = await h.call(
    '/api/v1/instruct',
    {
      text: 'Bob valid dependent task',
      requestId: 'idor-bob-own-instruct',
      dependsOn: [bobTicket.id],
    },
    h.tokens.bob,
  )
  assert.equal(bobOwnInstruct.status, 200)

  const bobOwnAsk = await h.call(
    '/api/v1/ask',
    {
      text: 'Bob valid dependent ask',
      requestId: 'idor-bob-own-ask',
      dependsOn: [bobTicket.id],
    },
    h.tokens.bob,
  )
  assert.equal(bobOwnAsk.status, 200)
  await h.hub.drain()

  const bobDepTicket = h.hub.tickets().find((x) => x.title === 'Bob valid dependent task')!
  assert.deepEqual(bobDepTicket.dependsOn, [bobTicket.id])

  const bobOwnDeps = await h.call(
    '/api/v1/tickets/deps',
    { ticketId: bobDepTicket.id, dependsOn: [bobTicket.id] },
    h.tokens.bob,
  )
  assert.equal(bobOwnDeps.status, 200)

  // Admin alice can still reference bob's ticket in dependsOn across all three endpoints.
  const adminDeps = await h.call('/api/v1/tickets/deps', {
    ticketId: adminTicket.id,
    dependsOn: [bobTicket.id],
  })
  assert.equal(adminDeps.status, 200)

  const adminInstruct = await h.call('/api/v1/instruct', {
    text: 'Admin dependent task',
    requestId: 'idor-admin-dep',
    dependsOn: [bobTicket.id],
  })
  assert.equal(adminInstruct.status, 200)

  const adminAsk = await h.call('/api/v1/ask', {
    text: 'Admin dependent ask',
    requestId: 'idor-admin-ask',
    dependsOn: [bobTicket.id],
  })
  assert.equal(adminAsk.status, 200)
})

test('GET /api/v1/health returns unauthenticated liveness and identity with CORS headers', async (t) => {
  const h = await clientHub(t)
  const res = await fetch(`${h.url}/api/v1/health`)
  assert.equal(res.status, 200)
  assert.equal(res.headers.get('access-control-allow-origin'), '*')
  const body = (await res.json()) as {
    service: string
    ok: boolean
    pid: number
    commit?: string | null
  }
  assert.equal(body.service, 'superagent-hub')
  assert.equal(body.ok, true)
  assert.equal(body.pid, process.pid)
  // A hub that was not given build info reports no version fields at all.
  assert.equal('commit' in body, false)
})

test('GET /api/v1/health reports the build the hub process loaded', async (t) => {
  const buildInfo = {
    commit: '40603f36b3e987f59fa6519800ededb4c5195239',
    dirty: true,
    startedAt: 1_700_000_000_000,
  }
  const h = await clientHub(t, { overrides: { buildInfo } })
  const res = await fetch(`${h.url}/api/v1/health`)
  assert.equal(res.status, 200)
  const body = (await res.json()) as { commit: string | null; dirty: boolean; startedAt: number }
  assert.equal(body.commit, buildInfo.commit)
  assert.equal(body.dirty, true)
  assert.equal(body.startedAt, buildInfo.startedAt)
})

test('Main Session Inbox Phase 1: standalone tickets attach compact taskCard in main, keep short replies inline, retain full body in messages, and live-hydrate phase', async (t) => {
  const longBody = [
    '# Root Cause Analysis',
    '',
    'Identified the race condition in connection pool cleanup during reconnect.',
    '',
    '```ts',
    'pool.drain().finally(() => pool.reset())',
    '```',
    '',
    'Full reproduction trace and benchmark comparison across 12 runs. '.repeat(6),
  ].join('\n')

  let runIdx = 0
  const agent = new ScriptedAgent(() => {
    runIdx += 1
    if (runIdx === 1) {
      return [
        {
          type: 'report',
          status: 'ready',
          summary: longBody,
          needsDecision: true,
          deliverable: {
            title: 'Pool Cleanup Fix',
            body: longBody,
            links: ['https://github.com/acme/repo/pull/42'],
          },
        },
      ]
    }
    return [{ type: 'report', status: 'ready', summary: 'All 3 checks passed.' }]
  })

  const roles: RoleConfig[] = [
    {
      name: 'coder',
      collaboration: 'solo',
      workers: ['w-coder'],
      prompt: 'Code.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    },
  ]
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': agent },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      roles,
      settings: {
        ...DEFAULT_SETTINGS,
        defaultRole: 'coder',
        placement: {
          ...DEFAULT_SETTINGS.placement,
          classes: { 'coder.high': { needs: ['tools:write'] } },
        },
      },
    },
  })

  // 1. Long report with needsDecision -> compact taskCard in main (`hasFullReport: true`), full body in `/api/v1/messages`.
  const askLong = await h.call('/api/v1/instruct', {
    text: 'diagnose pool leak',
    requestId: 'tc-long-1',
  })
  assert.equal(askLong.status, 200)
  const doneLong = await follow(h, askLong.body.triggerId)
  assert.equal(doneLong.phase, 'person/review')

  const conv1 = await h.call('/api/v1/conversation', { after: 0, to: 'main' })
  const longItem = (
    conv1.body.items as Array<{
      speaker: string
      ticketId?: string
      text: string
      taskCard?: {
        ticketId: string
        phase: string
        event: string
        summary: string
        links?: string[]
        needsPerson?: boolean
        hasFullReport?: boolean
      }
    }>
  ).find((i) => i.speaker === 'role' && i.ticketId === doneLong.ticketId)
  assert.ok(longItem?.taskCard, 'long role report must attach taskCard')
  assert.equal(longItem!.taskCard!.hasFullReport, true)
  assert.equal(longItem!.taskCard!.needsPerson, true)
  assert.equal(longItem!.taskCard!.phase, 'person/review')
  assert.deepEqual(longItem!.taskCard!.links, ['https://github.com/acme/repo/pull/42'])
  assert.ok(longItem!.text.length <= 280, 'main bubble text must be compact summary')
  assert.equal(longItem!.text, longItem!.taskCard!.summary)

  const msgs = await h.call('/api/v1/messages', { ticketId: doneLong.ticketId })
  assert.ok(
    (msgs.body.messages as Array<{ body: string }>).some((m) =>
      m.body.includes('pool.drain().finally'),
    ),
    'full report must remain intact in ticket messages',
  )

  // Closing the ticket live-hydrates `taskCard.phase` to `ended` and `needsPerson` to `false`.
  const closed = await h.call('/api/v1/close', { ticketId: doneLong.ticketId })
  assert.equal(closed.status, 200)
  const convHydrated = await h.call('/api/v1/conversation', { after: 0, to: 'main' })
  const hydratedCard = (
    convHydrated.body.items as Array<{
      ticketId?: string
      taskCard?: { phase: string; needsPerson?: boolean }
    }>
  ).find((i) => i.ticketId === doneLong.ticketId && i.taskCard)?.taskCard
  assert.equal(hydratedCard?.phase, 'ended')
  assert.equal(hydratedCard?.needsPerson, false)

  // 2. Short inline reply -> `hasFullReport: false` and verbatim text preserved in `taskCard.summary`.
  const askShort = await h.call('/api/v1/instruct', {
    text: 'check status',
    requestId: 'tc-short-1',
  })
  assert.equal(askShort.status, 200)
  const doneShort = await follow(h, askShort.body.triggerId)
  const convShort = await h.call('/api/v1/conversation', { after: conv1.body.cursor, to: 'main' })
  const shortItem = (
    convShort.body.items as Array<{
      speaker: string
      ticketId?: string
      text: string
      taskCard?: { hasFullReport?: boolean; summary: string }
    }>
  ).find((i) => i.speaker === 'role' && i.ticketId === doneShort.ticketId)
  assert.ok(shortItem?.taskCard)
  assert.equal(shortItem!.taskCard!.hasFullReport, false)
  assert.equal(shortItem!.text, 'All 3 checks passed.')
  assert.equal(shortItem!.taskCard!.summary, 'All 3 checks passed.')

  // Ticket list exposes createdAt/updatedAt timestamps for board elapsed indicators.
  const ticketsRes = await h.call('/api/v1/tickets', {})
  assert.equal(ticketsRes.status, 200)
  const listed = (
    ticketsRes.body.tickets as Array<{ id: string; createdAt?: number; updatedAt?: number }>
  ).find((x) => x.id === doneShort.ticketId)
  assert.ok(listed && typeof listed.createdAt === 'number' && listed.createdAt > 0)
  assert.ok(typeof listed.updatedAt === 'number' && listed.updatedAt >= listed.createdAt)
})

test('rich worker progress merges tool start/end by callId, deduplicates status-only thinking, pushes activity via WS, hydrates TicketView, and never wakes MainSession', async (t) => {
  let step = 0
  const agent = new ScriptedAgent(() => [
    { type: 'thinking' },
    { type: 'thinking' },
    { type: 'tool', name: 'Bash', callId: 'c-ok', target: 'npm test' },
    { type: 'tool_result', callId: 'c-ok', name: 'Bash', ok: true, durationMs: 1800 },
    { type: 'tool', name: 'Read', callId: 'c-err', target: 'src/missing.ts' },
    {
      type: 'tool_result',
      callId: 'c-err',
      name: 'Read',
      ok: false,
      durationMs: 42,
      detail: 'ENOENT: src/missing.ts',
    },
    { type: 'tool', name: 'Edit', callId: 'c-orphan', target: 'src/app.ts' },
    { type: 'text', text: 'Patched handler cleanly.' },
    { type: 'report', status: 'ready', summary: 'Done patching.' },
  ])
  const mainSession = new AcceptAllMainSession()
  const h = await clientHub(t, { agent, overrides: { mainSession } })

  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(h.tokens.alice)}`,
  )
  await new Promise<void>((r, j) => {
    ws.onopen = () => r()
    ws.onerror = j
  })
  t.after(() => ws.close())

  const activityPushes: Array<{
    ticketId?: string
    activity?: { id: number; kind: string; text: string; meta?: any }
  }> = []
  ws.addEventListener('message', (ev) => {
    const parsed = JSON.parse(String(ev.data))
    if (parsed.event === 'hub.changed' && parsed.kind === 'ticket.activity' && parsed.activity) {
      activityPushes.push(parsed)
    }
  })

  const asked = await h.call('/api/v1/ask', { text: 'fix handler', requestId: 'rich-act-1' })
  const done = await follow(h, asked.body.triggerId)
  step++
  assert.ok(step === 1)

  // Allow microtasks from notifyChange to flush across WS.
  await new Promise((r) => setTimeout(r, 80))

  const convo = await h.call('/api/v1/messages', { ticketId: done.ticketId })
  assert.equal(convo.status, 200)
  const acts = convo.body.activity as Array<{ id: number; kind: string; text: string; meta?: any }>

  // Expect 1 thinking row (deduped), 3 merged tool rows (no duplicate start+end), and 1 text row = 5 rows total.
  assert.equal(acts.length, 5)
  assert.equal(acts[0].kind, 'thinking')
  assert.equal(acts[0].text, '正在思考…')
  assert.equal(acts[0].meta?.status, 'ok') // Settled when first tool started!

  assert.equal(acts[1].kind, 'tool')
  assert.equal(acts[1].meta?.callId, 'c-ok')
  assert.equal(acts[1].meta?.target, 'npm test')
  assert.equal(acts[1].meta?.status, 'ok')
  assert.equal(acts[1].meta?.durationMs, 1800)

  assert.equal(acts[2].kind, 'tool')
  assert.equal(acts[2].meta?.callId, 'c-err')
  assert.equal(acts[2].meta?.status, 'error')
  assert.equal(acts[2].meta?.detail, 'ENOENT: src/missing.ts')

  // Orphaned running tool is settled when assignment.ended runs.
  assert.equal(acts[3].kind, 'tool')
  assert.equal(acts[3].meta?.callId, 'c-orphan')
  assert.equal(acts[3].meta?.status, 'ok')

  assert.equal(acts[4].kind, 'text')
  assert.equal(acts[4].text, 'Patched handler cleanly.')

  // WS pushes carried `activity` payloads including both initial running and updated ok states.
  const ticketPushes = activityPushes.filter((p) => p.ticketId === done.ticketId)
  assert.ok(
    ticketPushes.some(
      (p) => p.activity?.id === acts[1].id && p.activity?.meta?.status === 'running',
    ),
  )
  assert.ok(
    ticketPushes.some((p) => p.activity?.id === acts[1].id && p.activity?.meta?.status === 'ok'),
  )

  // GET /api/v1/tickets hydrates latestActivity and activityCount without N+1 queries.
  const ticketsRes = await h.call('/api/v1/tickets', {})
  assert.equal(ticketsRes.status, 200)
  const listed = (ticketsRes.body.tickets as Array<any>).find((x) => x.id === done.ticketId)
  assert.equal(listed.activityCount, 5)
  assert.equal(listed.latestActivity?.id, acts[4].id)
  assert.equal(listed.latestActivity?.text, 'Patched handler cleanly.')

  // Observation-only boundary: activity NEVER writes into journal and NEVER wakes MainSession again.
  const db = new DatabaseSync(h.dbPath)
  const journalActivityRows = db
    .prepare("SELECT COUNT(*) AS n FROM journal WHERE kind LIKE '%activity%'")
    .get() as { n: number }
  assert.equal(journalActivityRows.n, 0)
  db.close()
  assert.equal(mainSession.seen.length, 1)
})

test('roles/save returns 409 with activeTickets when deleting a role referenced by an open ticket', async (t) => {
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'waiting', summary: 'need confirmation before proceeding' },
  ])
  const runner = new Runner({
    agent,
    workRoot: tempDir('role-del-409-'),
    profiles: [
      {
        id: 'claude-high',
        agent: 'claude_code',
        provider: { name: 'anthropic', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
      },
    ],
  })
  const h = await clientHub(t, {
    agent,
    overrides: {
      executor: runner,
      roles: [
        {
          name: 'coder',
          prompt: 'Write code',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-6',
          },
          workers: ['claude-high'],
          collaboration: 'solo',
        },
        {
          name: 'researcher',
          prompt: 'Research',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-6',
          },
          workers: ['claude-high'],
          collaboration: 'solo',
        },
      ],
    },
  })

  const askRes = await h.call('/api/v1/ask', {
    text: 'hold open for role delete test',
    requestId: 'role-del-409',
    role: 'coder',
  })
  assert.equal(askRes.status, 200)
  await h.hub.drain()
  const ticketsRes = await h.call('/api/v1/tickets', {})
  assert.equal(ticketsRes.status, 200)
  const openTicketId = (ticketsRes.body.tickets as Array<{ id: string }>)[0]?.id
  assert.ok(openTicketId)

  const conflict = await h.call('/api/v1/roles/save', { delete: 'coder' })
  assert.equal(conflict.status, 409)
  assert.deepEqual(conflict.body.activeTickets, [openTicketId])

  const forced = await h.call('/api/v1/roles/save', { delete: 'coder', force: true })
  assert.equal(forced.status, 200)
  assert.deepEqual(
    (forced.body.roles as Array<{ name: string }>).map((r) => r.name),
    ['researcher'],
  )
})

test('L1+L2+L3 live run analysis, incremental run/stream, secret redaction, ownership check, and latestActivity slimming', async (t) => {
  const archiveDir = tempDir('sa-live-stream-')
  const partialLine =
    '{"type":"assistant","message":{"content":[{"type":"text","text":"partial tail'
  const line1 = JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-live' })
  const line2 = JSON.stringify({
    type: 'assistant',
    message: {
      content: [
        { type: 'thinking', thinking: 'Investigate TOKEN=sk-secret-value auth bug' },
        { type: 'tool_use', id: 'tu-1', name: 'Bash', input: { command: 'npm test' } },
      ],
    },
  })
  writeFileSync(join(archiveDir, 'stream.jsonl'), `${line1}\n${line2}\n${partialLine}`)
  writeFileSync(join(archiveDir, 'stderr.log'), 'warn: Authorization: Bearer abcdef123456\n')

  let resolveRun!: () => void
  const runDone = new Promise<void>((r) => {
    resolveRun = r
  })
  let active = false
  let startedResolve!: (aid: string) => void
  const startedPromise = new Promise<string>((r) => {
    startedResolve = r
  })
  let eventsRef!: ExecutorEvents
  let launchedSpec!: AssignmentSpec
  const liveExecutor: Executor = {
    profiles: [
      {
        id: 'w-live',
        agent: 'fake',
        provider: { name: 'anthropic', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
      },
    ],
    attach(e) {
      eventsRef = e
    },
    launch(spec) {
      active = true
      launchedSpec = spec
      eventsRef.started(
        spec.assignmentId,
        'sess-live',
        { agent: 'fake', profile: 'w-live' },
        { archive: archiveDir },
      )
      eventsRef.activity?.(spec.assignmentId, {
        kind: 'thinking',
        text: '正在思考…',
        meta: { status: 'running', actor: 'worker' },
      })
      eventsRef.activity?.(spec.assignmentId, {
        kind: 'thinking',
        text: '正在思考…',
        meta: { status: 'ok', actor: 'worker', thinkingText: 'FULL_THINKING_BODY' },
      })
      eventsRef.activity?.(spec.assignmentId, {
        kind: 'todo',
        text: '1/2 · Run tests',
        meta: {
          actor: 'worker',
          target: '1/2 · Run tests',
          todos: [
            { content: 'Patch bug', status: 'completed' },
            { content: 'Run tests', status: 'in_progress' },
          ],
        },
      })
      eventsRef.activity?.(spec.assignmentId, {
        kind: 'tool',
        text: 'Edit',
        meta: {
          callId: 'ed-1',
          tool: 'Edit',
          target: 'src/auth.ts',
          status: 'running',
          actor: 'worker',
          inputSummary: '- old\n+ new',
        },
      })
      eventsRef.activity?.(spec.assignmentId, {
        kind: 'tool',
        text: 'Edit',
        meta: {
          callId: 'ed-1',
          tool: 'Edit',
          target: 'src/auth.ts',
          status: 'ok',
          durationMs: 42,
          actor: 'worker',
          output: 'FULL_TOOL_OUTPUT_BODY',
        },
      })
      startedResolve(spec.assignmentId)
    },
    busy() {
      return active
    },
    idle() {
      return runDone
    },
    async cancel() {
      active = false
      resolveRun()
    },
    async close() {
      active = false
      resolveRun()
    },
  }

  const h = await clientHub(t, { overrides: { executor: liveExecutor } })
  const asked = await h.call('/api/v1/ask', { text: 'fix live stream', requestId: 'live-stream-1' })
  assert.equal(asked.status, 200)
  await h.hub.drain({ untilRunning: true })
  const assignmentId = await startedPromise
  const ticketId = launchedSpec.ticketId

  // 1. Live /api/v1/run reports running: true and live archive analysis while still running.
  const runRes = await h.call('/api/v1/run', { assignmentId })
  assert.equal(runRes.status, 200)
  assert.equal(runRes.body.running, true)
  assert.ok(Array.isArray(runRes.body.files) && runRes.body.files.includes('stream.jsonl'))
  assert.ok(runRes.body.analysis?.timingBreakdown)
  assert.ok(typeof runRes.body.analysis.timingBreakdown.totalMs === 'number')

  // 1b. Non-owner is blocked from /api/v1/run with 403, while readonly_debug can inspect non-secret runs.
  const forbiddenRun = await h.call('/api/v1/run', { assignmentId }, h.tokens.bob)
  assert.equal(forbiddenRun.status, 403)
  const dbgUser = await h.call('/api/v1/users/add', { login: 'run-dbg', scope: 'readonly_debug' })
  assert.equal(dbgUser.status, 200)
  const dbgToken = dbgUser.body.token as string
  const dbgRunRes = await h.call('/api/v1/run', { assignmentId }, dbgToken)
  assert.equal(dbgRunRes.status, 200)
  assert.equal(dbgRunRes.body.running, true)
  assert.ok(dbgRunRes.body.analysis?.timingBreakdown)

  // 2. Non-owner is blocked from /api/v1/run/stream with 403.
  const forbidden = await h.call('/api/v1/run/stream', { assignmentId }, h.tokens.bob)
  assert.equal(forbidden.status, 403)

  // 3. Incremental /api/v1/run/stream respects line boundary, redacts secrets, and skips trailing partial line.
  const chunk1 = await h.call('/api/v1/run/stream', { assignmentId, offset: 0, stderrOffset: 0 })
  assert.equal(chunk1.status, 200)
  assert.equal(chunk1.body.running, true)
  assert.equal(chunk1.body.restricted, false)
  assert.equal(chunk1.body.events.length, 2)
  assert.equal(JSON.stringify(chunk1.body).includes('sk-secret-value'), false)
  assert.equal(JSON.stringify(chunk1.body).includes('abcdef123456'), false)
  assert.equal(JSON.stringify(chunk1.body).includes('partial tail'), false)
  assert.match(chunk1.body.stderr, /Bearer \[REDACTED\]/)

  // Complete the partial line and read only the new delta from nextOffset.
  const fullStream = `${line1}\n${line2}\n${JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'partial tail finished' }] } })}\n`
  writeFileSync(join(archiveDir, 'stream.jsonl'), fullStream)
  const chunk2 = await h.call('/api/v1/run/stream', {
    assignmentId,
    offset: chunk1.body.nextOffset,
    stderrOffset: chunk1.body.nextStderrOffset,
  })
  assert.equal(chunk2.status, 200)
  assert.equal(chunk2.body.events.length, 1)
  assert.match(chunk2.body.events[0].summary, /partial tail finished/)
  assert.equal(chunk2.body.stderr, '')

  // 4. Messages endpoint exposes full rich activity (thinking merged in-place, todos, inputSummary, output).
  const msgs = await h.call('/api/v1/messages', { ticketId })
  assert.equal(msgs.status, 200)
  const acts = msgs.body.activity as Array<{
    kind: string
    text: string
    meta?: Record<string, unknown>
  }>
  const thinkingRows = acts.filter((a) => a.kind === 'thinking')
  assert.equal(thinkingRows.length, 1)
  assert.equal(thinkingRows[0].meta?.status, 'ok')
  assert.equal(thinkingRows[0].meta?.thinkingText, 'FULL_THINKING_BODY')
  const editRows = acts.filter((a) => a.kind === 'tool' && a.text === 'Edit')
  assert.equal(editRows.length, 1)
  assert.equal(editRows[0].meta?.inputSummary, '- old\n+ new')
  assert.equal(editRows[0].meta?.output, 'FULL_TOOL_OUTPUT_BODY')
  assert.ok(acts.some((a) => a.kind === 'todo' && Array.isArray(a.meta?.todos)))

  // 5. /api/v1/tickets latestActivity strips heavy verbose fields (output, inputSummary, thinkingText).
  const ticketsRes = await h.call('/api/v1/tickets', {})
  const summary = (
    ticketsRes.body.tickets as Array<{
      id: string
      latestActivity?: { meta?: Record<string, unknown> }
    }>
  ).find((x) => x.id === ticketId)
  assert.ok(summary?.latestActivity)
  assert.equal(summary!.latestActivity!.meta?.output, undefined)
  assert.equal(summary!.latestActivity!.meta?.inputSummary, undefined)
  assert.equal(summary!.latestActivity!.meta?.thinkingText, undefined)

  // 6. Standing Rule #1: journal never contains raw thinkingText or tool output.
  const db = new DatabaseSync(h.dbPath)
  const journalHits = db
    .prepare(
      "SELECT COUNT(*) AS n FROM journal WHERE data LIKE '%FULL_THINKING_BODY%' OR data LIKE '%FULL_TOOL_OUTPUT_BODY%'",
    )
    .get() as { n: number }
  assert.equal(journalHits.n, 0)

  // 7. Secret data class restricts /api/v1/run and /api/v1/run/stream completely.
  const pRow = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(ticketId) as {
    placement: string | null
  }
  const nextPlacement = {
    ...(pRow?.placement ? (JSON.parse(pRow.placement) as Record<string, unknown>) : {}),
    dataClass: 'secret',
  }
  db.prepare('UPDATE ticket SET placement = ? WHERE id = ?').run(
    JSON.stringify(nextPlacement),
    ticketId,
  )
  db.close()
  for (const token of [undefined, dbgToken]) {
    const restrictedRunRes = await h.call('/api/v1/run', { assignmentId }, token)
    assert.equal(restrictedRunRes.status, 200)
    assert.equal(restrictedRunRes.body.running, true)
    assert.equal(restrictedRunRes.body.restricted, true)
    assert.equal(restrictedRunRes.body.restrictionReason, 'secret_data_class')
    assert.equal(restrictedRunRes.body.files, undefined)
    assert.equal(restrictedRunRes.body.analysis, undefined)
    assert.equal(restrictedRunRes.body.data?.archive, undefined)
    const serialized = JSON.stringify(restrictedRunRes.body)
    assert.equal(serialized.includes('npm test'), false)
    assert.equal(serialized.includes('sk-secret-value'), false)
    assert.equal(serialized.includes(archiveDir), false)
  }
  const restrictedRes = await h.call('/api/v1/run/stream', { assignmentId })
  assert.equal(restrictedRes.status, 200)
  assert.equal(restrictedRes.body.restricted, true)
  assert.equal(restrictedRes.body.restrictionReason, 'secret_data_class')
  assert.deepEqual(restrictedRes.body.events, [])
  assert.equal(restrictedRes.body.stderr, '')

  eventsRef.report(assignmentId, { status: 'ready', summary: 'done' })
  active = false
  eventsRef.ended(assignmentId, { reason: 'turn_end' })
  resolveRun()
  await runDone
  await h.hub.drain()
})

test('debug/archive, debug/assignment, debug/ticket, and debug/bundle enforce secret_data_class for readonly_debug and non-admin initiators', async (t) => {
  const PROMPT_MARKER = 'CONFIDENTIAL_PROMPT_SENTINEL_1'
  const INPUT_MARKER = 'CONFIDENTIAL_INPUT_SENTINEL_1'
  const ARCHIVE_MARKER = 'CONFIDENTIAL_ARCHIVE_SENTINEL_1'
  const REPORT_MARKER = 'CONFIDENTIAL_REPORT_SENTINEL_1'
  const ACTIVITY_MARKER = 'CONFIDENTIAL_ACTIVITY_SENTINEL_1'
  const QUEUE_MARKER = 'CONFIDENTIAL_QUEUE_SENTINEL_1'
  const PUBLIC_ARCHIVE_MARKER = 'PUBLIC_STDERR_SENTINEL_1'

  const archiveRoot = tempDir('sa-secret-debug-archives-')
  const archiveByAssignment = new Map<string, string>()
  let secretTicketId = ''
  let publicTicketId = ''
  let eventsRef!: ExecutorEvents

  const fakeExecutor: Executor = {
    profiles: [
      {
        id: 'w-secret-debug',
        agent: 'claude_code',
        provider: { name: 'local', kind: 'local' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
      },
    ],
    attach(e) {
      eventsRef = e
    },
    launch(spec) {
      const dir = join(archiveRoot, spec.assignmentId)
      mkdirSync(dir, { recursive: true })
      archiveByAssignment.set(spec.assignmentId, dir)
      const isSecretTicket = spec.context.some((c) => c.text.includes(INPUT_MARKER))
      if (isSecretTicket) secretTicketId = spec.ticketId
      else publicTicketId = spec.ticketId
      const marker = isSecretTicket ? ARCHIVE_MARKER : PUBLIC_ARCHIVE_MARKER
      writeFileSync(join(dir, 'context.json'), JSON.stringify({ marker, context: spec.context }))
      writeFileSync(join(dir, 'stderr.log'), `stderr line ${marker}\n`)
      writeFileSync(join(dir, 'stream.jsonl'), `${JSON.stringify({ type: 'log', marker })}\n`)
      writeFileSync(join(dir, 'invocation.json'), JSON.stringify({ marker }))
      writeFileSync(join(dir, 'summary.json'), JSON.stringify({ marker }))
      eventsRef.started(
        spec.assignmentId,
        `sess-${spec.assignmentId}`,
        { agent: 'claude_code', profile: 'w-secret-debug' },
        { archive: dir },
      )
      eventsRef.activity?.(spec.assignmentId, {
        kind: 'tool',
        text: isSecretTicket ? ACTIVITY_MARKER : 'public-tool-activity',
        meta: { output: isSecretTicket ? ACTIVITY_MARKER : 'public-output' },
      })
      eventsRef.report(spec.assignmentId, {
        status: 'ready',
        summary: isSecretTicket ? REPORT_MARKER : 'public-report-summary',
      })
      eventsRef.ended(spec.assignmentId, {
        reason: 'turn_end',
        run: {
          archive: dir,
          outcome: 'turn_end',
          startedAt: Date.now() - 50,
          endedAt: Date.now(),
          exitCodes: [0],
          repairs: 0,
        },
      })
    },
    busy: () => false,
    idle: async () => {},
    cancel: async () => {},
    close: async () => {},
  }

  const h = await clientHub(t, {
    overrides: {
      allowlist: ['alice', 'bob', 'carol'],
      executor: fakeExecutor,
    },
  })
  const carolToken = h.hub.users.add('carol', { admin: false })
  const dbgUser = await h.call('/api/v1/users/add', { login: 'dbg-sec', scope: 'readonly_debug' })
  assert.equal(dbgUser.status, 200)
  const dbgToken = dbgUser.body.token as string

  // Non-admin initiator bob creates both a ticket that will be classified as secret and a non-secret ticket.
  const secretAsk = await h.call(
    '/api/v1/ask',
    { text: `Handle ${INPUT_MARKER}`, requestId: 'secret-debug-1' },
    h.tokens.bob,
  )
  assert.equal(secretAsk.status, 200)
  await h.hub.drain()

  const publicAsk = await h.call(
    '/api/v1/ask',
    { text: 'Handle public non-secret task', requestId: 'public-debug-1' },
    h.tokens.bob,
  )
  assert.equal(publicAsk.status, 200)
  await h.hub.drain()

  assert.ok(secretTicketId)
  assert.ok(publicTicketId)

  // Seed dataClass='secret', prompt marker, input row, and outbox queue row.
  const db = new DatabaseSync(h.dbPath)
  const secretAssignRow = db
    .prepare('SELECT id FROM assignment WHERE ticket_id = ? ORDER BY created_at DESC LIMIT 1')
    .get(secretTicketId) as { id: string } | undefined
  assert.ok(secretAssignRow?.id)
  const secretAssignmentId = secretAssignRow.id
  const secretArchiveDir = archiveByAssignment.get(secretAssignmentId)!
  assert.ok(secretArchiveDir)

  const publicAssignRow = db
    .prepare('SELECT id FROM assignment WHERE ticket_id = ? ORDER BY created_at DESC LIMIT 1')
    .get(publicTicketId) as { id: string } | undefined
  assert.ok(publicAssignRow?.id)
  const publicAssignmentId = publicAssignRow.id

  const pRow = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(secretTicketId) as {
    placement: string | null
  }
  const nextPlacement = {
    ...(pRow?.placement ? (JSON.parse(pRow.placement) as Record<string, unknown>) : {}),
    initiator: 'bob',
    dataClass: 'secret',
  }
  db.prepare('UPDATE ticket SET placement = ? WHERE id = ?').run(
    JSON.stringify(nextPlacement),
    secretTicketId,
  )
  db.prepare('UPDATE assignment SET prompt = ? WHERE id = ?').run(
    `Execute confidential instructions ${PROMPT_MARKER}`,
    secretAssignmentId,
  )
  db.prepare('INSERT INTO input (ticket_id, item) VALUES (?, ?)').run(
    secretTicketId,
    JSON.stringify({ kind: 'message', text: `Follow-up ${INPUT_MARKER}` }),
  )
  db.prepare('INSERT INTO input (ticket_id, item) VALUES (?, ?)').run(
    publicTicketId,
    JSON.stringify({ kind: 'message', text: 'Public follow-up input' }),
  )
  db.prepare(
    'INSERT INTO outbox (ticket_id, address, body, attempts, next_at, sent) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    secretTicketId,
    JSON.stringify({ source: 'cli', threadId: 'secret-thread' }),
    `Pending secret outbox message ${QUEUE_MARKER}`,
    0,
    Date.now() + 60_000,
    0,
  )
  db.close()

  // 1. Both readonly_debug and non-admin initiator bob get restricted responses across all four debug routes.
  for (const token of [dbgToken, h.tokens.bob]) {
    const runRes = await h.call('/api/v1/run', { assignmentId: secretAssignmentId }, token)
    assert.equal(runRes.status, 200)
    assert.equal(runRes.body.restricted, true)
    assert.equal(runRes.body.restrictionReason, 'secret_data_class')

    for (const file of ['context.json', 'stderr.log'] as const) {
      const archiveRes = await h.call(
        '/api/v1/debug/archive',
        { assignmentId: secretAssignmentId, file },
        token,
      )
      assert.equal(archiveRes.status, 200)
      assert.equal(archiveRes.body.restricted, true)
      assert.equal(archiveRes.body.restrictionReason, 'secret_data_class')
      assert.equal(archiveRes.body.content, '')
      assert.equal(archiveRes.body.totalBytes, 0)
      assert.equal(JSON.stringify(archiveRes.body).includes(ARCHIVE_MARKER), false)
    }

    const assignRes = await h.call(
      '/api/v1/debug/assignment',
      { assignmentId: secretAssignmentId },
      token,
    )
    assert.equal(assignRes.status, 200)
    assert.equal(assignRes.body.restricted, true)
    assert.equal(assignRes.body.restrictionReason, 'secret_data_class')
    assert.equal(assignRes.body.assignment.promptPreview, undefined)
    assert.equal(assignRes.body.archiveFiles, undefined)
    assert.equal(assignRes.body.ended?.data?.archive, undefined)
    for (const r of assignRes.body.reports as Array<{ data?: unknown }>) {
      assert.equal(r.data, undefined)
    }
    const assignSerialized = JSON.stringify(assignRes.body)
    assert.equal(assignSerialized.includes(PROMPT_MARKER), false)
    assert.equal(assignSerialized.includes(REPORT_MARKER), false)
    assert.equal(assignSerialized.includes(secretArchiveDir), false)

    const ticketRes = await h.call('/api/v1/debug/ticket', { ticketId: secretTicketId }, token)
    assert.equal(ticketRes.status, 200)
    assert.equal(ticketRes.body.restricted, true)
    assert.equal(ticketRes.body.restrictionReason, 'secret_data_class')
    assert.deepEqual(ticketRes.body.inputs, [])
    assert.deepEqual(ticketRes.body.reports, [])
    assert.equal(ticketRes.body.ticket.title, undefined)
    assert.equal(ticketRes.body.ticket.latestActivity, undefined)
    for (const a of ticketRes.body.assignments as Array<{ hasArchive?: unknown }>) {
      assert.equal(a.hasArchive, undefined)
    }
    for (const act of ticketRes.body.activities as Array<{ text?: unknown; meta?: unknown }>) {
      assert.equal(act.text, undefined)
      assert.equal(act.meta, undefined)
    }
    for (const msg of ticketRes.body.queues.outbox as Array<{
      bodyPreview?: unknown
      address?: unknown
    }>) {
      assert.equal(msg.bodyPreview, undefined)
      assert.equal(msg.address, undefined)
    }
    const ticketSerialized = JSON.stringify(ticketRes.body)
    assert.equal(ticketSerialized.includes(INPUT_MARKER), false)
    assert.equal(ticketSerialized.includes(REPORT_MARKER), false)
    assert.equal(ticketSerialized.includes(ACTIVITY_MARKER), false)
    assert.equal(ticketSerialized.includes(QUEUE_MARKER), false)
    assert.equal(ticketSerialized.includes(secretArchiveDir), false)

    const bundleJsonRes = await h.call(
      '/api/v1/debug/bundle',
      { scope: 'ticket', ref: secretTicketId, format: 'json' },
      token,
    )
    assert.equal(bundleJsonRes.status, 200)
    assert.equal(bundleJsonRes.body.bundle.restricted, true)
    assert.equal(bundleJsonRes.body.bundle.restrictionReason, 'secret_data_class')
    assert.equal(bundleJsonRes.body.bundle.ticket.restricted, true)
    assert.equal(bundleJsonRes.body.bundle.ticket.restrictionReason, 'secret_data_class')
    assert.equal(bundleJsonRes.body.bundle.latestStderrTail, undefined)
    const bundleJsonSerialized = JSON.stringify(bundleJsonRes.body)
    assert.equal(bundleJsonSerialized.includes(ARCHIVE_MARKER), false)
    assert.equal(bundleJsonSerialized.includes(INPUT_MARKER), false)
    assert.equal(bundleJsonSerialized.includes(REPORT_MARKER), false)
    assert.equal(bundleJsonSerialized.includes(QUEUE_MARKER), false)
    assert.equal(bundleJsonSerialized.includes(secretArchiveDir), false)

    const bundleMdRes = await h.call(
      '/api/v1/debug/bundle',
      { scope: 'ticket', ref: secretTicketId, format: 'markdown' },
      token,
    )
    assert.equal(bundleMdRes.status, 200)
    assert.equal(bundleMdRes.body.restricted, true)
    assert.equal(bundleMdRes.body.restrictionReason, 'secret_data_class')
    const md = bundleMdRes.body.markdown as string
    assert.match(md, /Restricted: true \(secret_data_class\)/)
    assert.equal(md.includes(ARCHIVE_MARKER), false)
    assert.equal(md.includes(INPUT_MARKER), false)
    assert.equal(md.includes(REPORT_MARKER), false)
    assert.equal(md.includes(secretArchiveDir), false)
  }

  // 2. Shared inspect helpers enforce secret_data_class directly (protecting WS, control, offline-debug).
  const directArchive = await h.hub.apiDeps.inspect.debugArchive(secretAssignmentId, {
    file: 'context.json',
  })
  assert.equal(directArchive.ok, true)
  assert.equal('restricted' in directArchive && directArchive.restricted, true)
  assert.equal(directArchive.content, '')

  const directAssign = h.hub.apiDeps.inspect.debugAssignment(secretAssignmentId)
  assert.ok(directAssign)
  assert.equal(directAssign.restricted, true)
  assert.equal('promptPreview' in directAssign.assignment, false)
  assert.equal('archiveFiles' in directAssign, false)

  const directTicket = h.hub.apiDeps.inspect.debugTicket(secretTicketId)
  assert.ok(directTicket)
  assert.equal(directTicket.restricted, true)
  assert.deepEqual(directTicket.inputs, [])
  assert.deepEqual(directTicket.reports, [])

  const directBundle = await h.hub.apiDeps.inspect.debugBundle({
    scope: 'ticket',
    ref: secretTicketId,
    format: 'json',
  })
  assert.equal(directBundle.format, 'json')
  assert.equal(directBundle.bundle.restricted, true)
  assert.equal('latestStderrTail' in directBundle.bundle, false)

  // 3. Non-owner non-admin user still receives 403 and missing resources keep 403 / 404 semantics.
  assert.equal(
    (await h.call('/api/v1/debug/archive', { assignmentId: secretAssignmentId }, carolToken))
      .status,
    403,
  )
  assert.equal(
    (await h.call('/api/v1/debug/assignment', { assignmentId: secretAssignmentId }, carolToken))
      .status,
    403,
  )
  assert.equal(
    (await h.call('/api/v1/debug/ticket', { ticketId: secretTicketId }, carolToken)).status,
    403,
  )
  assert.equal(
    (await h.call('/api/v1/debug/bundle', { scope: 'ticket', ref: secretTicketId }, carolToken))
      .status,
    403,
  )
  assert.equal(
    (await h.call('/api/v1/debug/assignment', { assignmentId: 'A-MISSING' }, dbgToken)).status,
    404,
  )
  assert.equal(
    (await h.call('/api/v1/debug/assignment', { assignmentId: 'A-MISSING' }, h.tokens.bob)).status,
    403,
  )

  // 4. Non-secret ticket preserves full redacted diagnostic views without regression.
  const pubArchive = await h.call(
    '/api/v1/debug/archive',
    { assignmentId: publicAssignmentId, file: 'stderr.log' },
    dbgToken,
  )
  assert.equal(pubArchive.status, 200)
  assert.equal(pubArchive.body.restricted, undefined)
  assert.match(pubArchive.body.content as string, new RegExp(PUBLIC_ARCHIVE_MARKER))

  const pubAssign = await h.call(
    '/api/v1/debug/assignment',
    { assignmentId: publicAssignmentId },
    dbgToken,
  )
  assert.equal(pubAssign.status, 200)
  assert.equal(pubAssign.body.restricted, undefined)
  assert.ok(typeof pubAssign.body.assignment.promptPreview === 'string')
  assert.ok(Array.isArray(pubAssign.body.archiveFiles) && pubAssign.body.archiveFiles.length > 0)

  const pubTicket = await h.call('/api/v1/debug/ticket', { ticketId: publicTicketId }, dbgToken)
  assert.equal(pubTicket.status, 200)
  assert.equal(pubTicket.body.restricted, undefined)
  assert.ok(Array.isArray(pubTicket.body.inputs) && pubTicket.body.inputs.length > 0)
  assert.ok(Array.isArray(pubTicket.body.reports) && pubTicket.body.reports.length > 0)
  assert.equal(pubTicket.body.assignments[0].hasArchive, true)

  const pubBundle = await h.call(
    '/api/v1/debug/bundle',
    { scope: 'ticket', ref: publicTicketId, format: 'json' },
    dbgToken,
  )
  assert.equal(pubBundle.status, 200)
  assert.equal(pubBundle.body.bundle.restricted, undefined)
  assert.ok(pubBundle.body.bundle.latestStderrTail)
  assert.match(
    pubBundle.body.bundle.latestStderrTail.content as string,
    new RegExp(PUBLIC_ARCHIVE_MARKER),
  )
})

test('debug/queues, debug/journal, debug/triggers, failed secret assignments, and hub/plan bundles enforce secret_data_class', async (t) => {
  const INPUT_MARKER = 'CONFIDENTIAL_LIVE_INPUT_SENTINEL_2'
  const ERROR_MARKER = 'CONFIDENTIAL_ERROR_SENTINEL_2'
  const QUEUE_MARKER = 'CONFIDENTIAL_DEAD_QUEUE_SENTINEL_2'
  const EFFECT_ERR_MARKER = 'CONFIDENTIAL_EFFECT_ERR_SENTINEL_2'
  const OUTBOX_ERR_MARKER = 'CONFIDENTIAL_OUTBOX_ERR_SENTINEL_2'
  const DECISION_NOTE_MARKER = 'CONFIDENTIAL_DECISION_NOTE_SENTINEL_2'
  const PUBLIC_INPUT_MARKER = 'PUBLIC_LIVE_INPUT_SENTINEL_2'
  const PUBLIC_QUEUE_MARKER = 'PUBLIC_QUEUE_SENTINEL_2'

  const archiveRoot = tempDir('sa-secret-debug-all-')
  let secretTicketId = ''
  let publicTicketId = ''
  let secretAssignmentId = ''
  let secretArchiveDir = ''
  let eventsRef!: ExecutorEvents

  const fakeExecutor: Executor = {
    profiles: [
      {
        id: 'w-secret-all',
        agent: 'claude_code',
        provider: { name: 'local', kind: 'local' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
      },
    ],
    attach(e) {
      eventsRef = e
    },
    launch(spec) {
      const dir = join(archiveRoot, spec.assignmentId)
      mkdirSync(dir, { recursive: true })
      const isSecret = spec.context.some((c) => c.text.includes(INPUT_MARKER))
      if (isSecret) {
        secretTicketId = spec.ticketId
        secretAssignmentId = spec.assignmentId
        secretArchiveDir = dir
      } else {
        publicTicketId = spec.ticketId
      }
      eventsRef.started(
        spec.assignmentId,
        `sess-${spec.assignmentId}`,
        { agent: 'claude_code', profile: 'w-secret-all' },
        { archive: dir },
      )
      if (isSecret) {
        eventsRef.ended(spec.assignmentId, {
          reason: 'error',
          message: `raw CLI stderr ${ERROR_MARKER}`,
          kind: 'environment',
          run: {
            archive: dir,
            outcome: 'error',
            failure: 'environment',
            startedAt: Date.now() - 50,
            endedAt: Date.now(),
            exitCodes: [1],
            repairs: 0,
          },
        })
      } else {
        eventsRef.report(spec.assignmentId, { status: 'ready', summary: 'public ok' })
        eventsRef.ended(spec.assignmentId, {
          reason: 'turn_end',
          run: {
            archive: dir,
            outcome: 'turn_end',
            startedAt: Date.now() - 50,
            endedAt: Date.now(),
            exitCodes: [0],
            repairs: 0,
          },
        })
      }
    },
    busy: () => false,
    idle: async () => {},
    cancel: async () => {},
    close: async () => {},
  }

  const h = await clientHub(t, {
    overrides: { allowlist: ['alice', 'bob'], executor: fakeExecutor },
  })
  const dbgUser = await h.call('/api/v1/users/add', { login: 'dbg-all', scope: 'readonly_debug' })
  assert.equal(dbgUser.status, 200)
  const dbgToken = dbgUser.body.token as string

  const secretAsk = await h.call(
    '/api/v1/ask',
    { text: `Process ${INPUT_MARKER}`, requestId: 'secret-all-1' },
    h.tokens.bob,
  )
  assert.equal(secretAsk.status, 200)
  await h.hub.drain()

  const publicAsk = await h.call(
    '/api/v1/ask',
    { text: `Process ${PUBLIC_INPUT_MARKER}`, requestId: 'public-all-1' },
    h.tokens.bob,
  )
  assert.equal(publicAsk.status, 200)
  await h.hub.drain()

  assert.ok(secretTicketId && secretAssignmentId && secretArchiveDir && publicTicketId)

  // Classify secret ticket as dataClass='secret', reopen into person/* with no ticket_title KV
  // (so status() falls back to firstInput), add secret decision.note, dead effect, dead outbox,
  // and a public outbox row to verify public rows stay visible.
  const db = new DatabaseSync(h.dbPath)
  const pRow = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(secretTicketId) as {
    placement: string | null
  }
  const nextPlacement = {
    ...(pRow?.placement ? (JSON.parse(pRow.placement) as Record<string, unknown>) : {}),
    initiator: 'bob',
    dataClass: 'secret',
  }
  db.prepare('UPDATE ticket SET placement = ?, ended = NULL WHERE id = ?').run(
    JSON.stringify(nextPlacement),
    secretTicketId,
  )
  db.prepare('DELETE FROM hub_state WHERE key = ?').run(`ticket_title:${secretTicketId}`)
  db.prepare('UPDATE decision SET note = ? WHERE ticket_id = ?').run(
    `Secret routing note ${DECISION_NOTE_MARKER}`,
    secretTicketId,
  )
  db.prepare(
    'INSERT INTO effect (kind, payload, attempts, next_at, done, last_error) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    'relay',
    JSON.stringify({ ticketId: secretTicketId, note: QUEUE_MARKER }),
    5,
    Date.now(),
    -1,
    `Effect boom ${EFFECT_ERR_MARKER}`,
  )
  db.prepare(
    'INSERT INTO outbox (ticket_id, address, body, attempts, next_at, sent, last_error) VALUES (?, ?, ?, ?, ?, ?, ?)',
  ).run(
    secretTicketId,
    JSON.stringify({ source: 'cli', threadId: 'secret-dead-thread' }),
    `Dead secret outbox ${QUEUE_MARKER}`,
    5,
    Date.now(),
    -1,
    `Outbox boom ${OUTBOX_ERR_MARKER}`,
  )
  db.prepare(
    'INSERT INTO outbox (ticket_id, address, body, attempts, next_at, sent) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(
    publicTicketId,
    JSON.stringify({ source: 'cli', threadId: 'public-thread' }),
    `Visible public outbox ${PUBLIC_QUEUE_MARKER}`,
    0,
    Date.now() + 60_000,
    0,
  )
  db.close()

  const secrets = [
    INPUT_MARKER,
    ERROR_MARKER,
    QUEUE_MARKER,
    EFFECT_ERR_MARKER,
    OUTBOX_ERR_MARKER,
    DECISION_NOTE_MARKER,
    secretArchiveDir,
  ]
  const assertNoSecrets = (label: string, payload: unknown) => {
    const serialized = typeof payload === 'string' ? payload : JSON.stringify(payload)
    for (const s of secrets) {
      assert.equal(serialized.includes(s), false, `${label} must not leak ${s}`)
    }
  }

  // 1. Failed secret assignment sanitizes endedReason and strips ended.data.message.
  const assignRes = await h.call(
    '/api/v1/debug/assignment',
    { assignmentId: secretAssignmentId },
    dbgToken,
  )
  assert.equal(assignRes.status, 200)
  assert.equal(assignRes.body.restricted, true)
  assert.equal(assignRes.body.assignment.endedReason, 'error')
  assert.equal('message' in (assignRes.body.ended?.data ?? {}), false)
  assertNoSecrets('debug/assignment', assignRes.body)

  const ticketRes = await h.call('/api/v1/debug/ticket', { ticketId: secretTicketId }, dbgToken)
  assert.equal(ticketRes.status, 200)
  assert.equal(ticketRes.body.restricted, true)
  assert.equal(ticketRes.body.assignments[0].endedReason, 'error')
  assertNoSecrets('debug/ticket', ticketRes.body)

  // 2. Ticket, Hub (default), and Plan bundles sanitize status.items, queues, and journal.
  for (const body of [
    { scope: 'ticket', ref: secretTicketId, format: 'json' },
    { scope: 'ticket', ref: secretTicketId, format: 'markdown' },
    { scope: 'hub', format: 'json' },
    { scope: 'plan', format: 'json' },
  ]) {
    const bundleRes = await h.call('/api/v1/debug/bundle', body, dbgToken)
    assert.equal(bundleRes.status, 200)
    assertNoSecrets(`debug/bundle(${body.scope}/${body.format})`, bundleRes.body)
  }

  // 3. Sibling readonly_debug routes enforce secret_data_class (scoped & unscoped) while preserving public rows.
  const secretQueues = await h.call(
    '/api/v1/debug/queues',
    { ticketId: secretTicketId, state: 'all' },
    dbgToken,
  )
  assert.equal(secretQueues.status, 200)
  assert.equal(secretQueues.body.restricted, true)
  assertNoSecrets('debug/queues(secret)', secretQueues.body)

  const allQueues = await h.call('/api/v1/debug/queues', { state: 'all' }, dbgToken)
  assert.equal(allQueues.status, 200)
  assertNoSecrets('debug/queues(all)', allQueues.body)
  assert.ok(
    JSON.stringify(allQueues.body).includes(PUBLIC_QUEUE_MARKER),
    'unscoped debug/queues should keep public ticket outbox visible',
  )

  const secretJournal = await h.call(
    '/api/v1/debug/journal',
    { ticketId: secretTicketId },
    dbgToken,
  )
  assert.equal(secretJournal.status, 200)
  assert.equal(secretJournal.body.restricted, true)
  assertNoSecrets('debug/journal(secret)', secretJournal.body)

  const allJournal = await h.call('/api/v1/debug/journal', { limit: 100 }, dbgToken)
  assert.equal(allJournal.status, 200)
  assertNoSecrets('debug/journal(all)', allJournal.body)

  const allTriggers = await h.call('/api/v1/debug/triggers', { limit: 50 }, dbgToken)
  assert.equal(allTriggers.status, 200)
  assertNoSecrets('debug/triggers(all)', allTriggers.body)
  assert.ok(
    JSON.stringify(allTriggers.body).includes(PUBLIC_INPUT_MARKER),
    'unscoped debug/triggers should keep public trigger preview visible',
  )
})

test('/api/v1/ws filters hub.changed by user ownership and readonly_debug scope while preserving shared metadata events', async (t) => {
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const h = await clientHub(t, {
    overrides: {
      allowlist: ['alice', 'bob', 'carol'],
      executor: new Runner({
        agents: {
          'w-coder': new ScriptedAgent(() => [
            { type: 'report', status: 'ready', summary: 'done' },
          ]),
        },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      roles: [
        {
          name: 'coder',
          prompt: 'Code.',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['w-coder'],
          collaboration: 'solo',
        },
      ],
      projects: [{ name: 'existing', kind: 'local', path: '/tmp/existing', ownerRole: 'coder' }],
    },
  })
  const carolToken = h.hub.users.add('carol', { admin: false })
  const debugToken = h.hub.users.add('debug-observer', { scope: 'readonly_debug' })

  const connect = async (token: string) => {
    const events: Array<{
      event?: string
      kind?: string
      ticketId?: string
      planId?: number
      proposalId?: string
      questionId?: string
    }> = []
    const ws = new WebSocket(
      `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(token)}`,
    )
    await new Promise<void>((resolve, reject) => {
      ws.onopen = () => resolve()
      ws.onerror = reject
    })
    t.after(() => ws.close())
    ws.addEventListener('message', (ev) => {
      const parsed = JSON.parse(String(ev.data)) as {
        event?: string
        kind?: string
        ticketId?: string
        planId?: number
        proposalId?: string
        questionId?: string
      }
      if (parsed.event === 'hub.changed') events.push(parsed)
    })
    return { ws, events }
  }

  const aliceWs = await connect(h.tokens.alice) // admin
  const bobWs = await connect(h.tokens.bob) // non-admin
  const carolWs = await connect(carolToken) // non-admin owner
  const debugWs = await connect(debugToken) // readonly_debug

  // 1. Non-admin Carol creates a ticket via /api/v1/ask.
  const carolAsk = await h.call(
    '/api/v1/ask',
    { text: 'carol secret task', requestId: 'ws-filter-carol-1' },
    carolToken,
  )
  assert.equal(carolAsk.status, 200)
  const done = await follow(h, carolAsk.body.triggerId, carolToken)
  const carolTicketId = done.ticketId as string
  assert.match(carolTicketId, /^T-/)
  await new Promise((r) => setTimeout(r, 50))

  // Carol (owner) and Alice (admin) receive Carol's ticket events; Bob and readonly_debug do not.
  assert.ok(carolWs.events.some((e) => e.ticketId === carolTicketId))
  assert.ok(aliceWs.events.some((e) => e.ticketId === carolTicketId))
  assert.equal(bobWs.events.filter((e) => e.ticketId === carolTicketId).length, 0)
  assert.equal(debugWs.events.filter((e) => e.ticketId === carolTicketId).length, 0)
  // readonly_debug never receives conversation or cli_message events.
  assert.equal(
    debugWs.events.filter((e) => e.kind === 'conversation' || e.kind === 'cli_message').length,
    0,
  )

  // 2. Non-admin Carol creates and then deletes a plan.
  const planCreate = await h.call(
    '/api/v1/plans/create',
    { title: 'Carol Private Plan' },
    carolToken,
  )
  assert.equal(planCreate.status, 200)
  const carolPlanId = planCreate.body.plan.id as number
  await new Promise((r) => setTimeout(r, 50))

  assert.ok(carolWs.events.some((e) => e.planId === carolPlanId))
  assert.ok(aliceWs.events.some((e) => e.planId === carolPlanId))
  assert.equal(bobWs.events.filter((e) => e.planId === carolPlanId).length, 0)
  assert.equal(debugWs.events.filter((e) => e.planId === carolPlanId).length, 0)

  // Deleting the plan removes its row before the post-commit change fires -> fails closed for non-admins.
  const carolPlanCountBeforeDelete = carolWs.events.filter((e) => e.planId === carolPlanId).length
  const alicePlanCountBeforeDelete = aliceWs.events.filter((e) => e.planId === carolPlanId).length
  const planDelete = await h.call('/api/v1/plans/delete', { planId: carolPlanId }, carolToken)
  assert.equal(planDelete.status, 200)
  await new Promise((r) => setTimeout(r, 50))

  assert.ok(
    aliceWs.events.filter((e) => e.planId === carolPlanId).length > alicePlanCountBeforeDelete,
  )
  assert.equal(
    carolWs.events.filter((e) => e.planId === carolPlanId).length,
    carolPlanCountBeforeDelete,
  )
  assert.equal(bobWs.events.filter((e) => e.planId === carolPlanId).length, 0)
  assert.equal(debugWs.events.filter((e) => e.planId === carolPlanId).length, 0)

  // 3. Shared hub metadata events (projects/save) still notify non-admin and readonly_debug clients.
  const projSave = await h.call('/api/v1/projects/save', {
    project: {
      name: 'shared-web',
      kind: 'git',
      gitUrl: 'https://github.com/acme/shared-web.git',
      ownerRole: 'coder',
    },
  })
  assert.equal(projSave.status, 200)
  await new Promise((r) => setTimeout(r, 50))

  assert.ok(aliceWs.events.some((e) => e.kind === 'projects'))
  assert.ok(bobWs.events.some((e) => e.kind === 'projects'))
  assert.ok(carolWs.events.some((e) => e.kind === 'projects'))
  assert.ok(debugWs.events.some((e) => e.kind === 'projects'))
})

test('reply rejects non-admin users (both non-allowlisted and allowlisted) on another user open ticket and allows hub admins', async (t) => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'Resumed by authorized user' },
        ]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'waiting', summary: 'Python 2 or 3?' },
        ],
  )
  const h = await clientHub(t, { agent, overrides: { allowlist: ['alice', 'carol'] } })
  const carolToken = h.hub.users.add('carol')
  const daveAdminToken = h.hub.users.add('dave', { admin: true })

  const asked = await h.call('/api/v1/ask', { text: 'write hello.py', requestId: 'own-r-1' })
  const first = await follow(h, asked.body.triggerId)
  assert.equal(first.phase, 'person/answer')
  assert.equal(agent.starts.length, 1)

  // Non-admin, non-allowlisted bob is rejected with 403 and cannot inject input or resume the agent.
  const bobReply = await h.call(
    '/api/v1/reply',
    {
      ticketId: first.ticketId,
      text: 'MARKER_UNAUTHORIZED_BOB_FOLLOWUP',
      requestId: 'bob-reply-1',
    },
    h.tokens.bob,
  )
  assert.equal(bobReply.status, 403)
  assert.match(bobReply.body.error, /only the person who asked or an admin/)

  // Non-admin, allowlisted carol is also rejected with 403 on alice's open ticket.
  const carolReply = await h.call(
    '/api/v1/reply',
    {
      ticketId: first.ticketId,
      text: 'MARKER_UNAUTHORIZED_CAROL_FOLLOWUP',
      requestId: 'carol-reply-1',
    },
    carolToken,
  )
  assert.equal(carolReply.status, 403)
  assert.match(carolReply.body.error, /only the person who asked or an admin/)

  // WebSocket reply also rejects bob with 403.
  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(h.tokens.bob)}`,
  )
  await new Promise<void>((r, j) => {
    ws.onopen = () => r()
    ws.onerror = j
  })
  t.after(() => ws.close())
  const wsReply = await new Promise<any>((resolve) => {
    const onMsg = (ev: MessageEvent) => {
      const msg = JSON.parse(String(ev.data))
      if (msg.id === 'ws-bob-reply') {
        ws.removeEventListener('message', onMsg)
        resolve(msg)
      }
    }
    ws.addEventListener('message', onMsg)
    ws.send(
      JSON.stringify({
        id: 'ws-bob-reply',
        op: 'reply',
        body: {
          ticketId: first.ticketId,
          text: 'MARKER_UNAUTHORIZED_WS_BOB',
          requestId: 'ws-bob-reply-1',
        },
      }),
    )
  })
  assert.equal(wsReply.ok, false)
  assert.equal(wsReply.status, 403)

  await h.hub.drain()
  assert.equal(agent.starts.length, 1)
  const msgsAfterDenied = await h.call('/api/v1/messages', { ticketId: first.ticketId })
  assert.equal(msgsAfterDenied.status, 200)
  const inputTexts = (msgsAfterDenied.body.inputs as Array<{ text: string }>).map((i) => i.text)
  assert.equal(
    inputTexts.some((txt) => txt.includes('MARKER_UNAUTHORIZED_')),
    false,
  )

  // A hub admin (even when not in allowlist) can reply and resume the ticket.
  const adminReply = await h.call(
    '/api/v1/reply',
    { ticketId: first.ticketId, text: 'Use Python 3', requestId: 'dave-reply-1' },
    daveAdminToken,
  )
  assert.equal(adminReply.status, 200)
  assert.equal(adminReply.body.disposition, 'fanned_out')
  const second = await follow(h, first.ticketId, daveAdminToken)
  assert.equal(second.phase, 'ended')
  assert.equal(agent.starts.length, 2)
  assert.match(readFileSync(agent.starts[1].contextFile, 'utf8'), /Use Python 3/)
})

test('sessions/notify enforces target authorization and forces sourceKind to external_api', async (t) => {
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'waiting', summary: 'Waiting for input' },
  ])
  const h = await clientHub(t, { agent, overrides: { allowlist: ['alice', 'bob'] } })

  // Create active tickets for alice (admin) and bob (non-admin).
  const aliceAsk = await h.call(
    '/api/v1/ask',
    { text: 'alice task', requestId: 'notify-a1' },
    h.tokens.alice,
  )
  assert.equal(aliceAsk.status, 200)
  const aliceSettled = await follow(h, aliceAsk.body.triggerId, h.tokens.alice)
  const aliceTicketId = aliceSettled.ticketId as string

  const bobAsk = await h.call(
    '/api/v1/ask',
    { text: 'bob task', requestId: 'notify-b1' },
    h.tokens.bob,
  )
  assert.equal(bobAsk.status, 200)
  const bobSettled = await follow(h, bobAsk.body.triggerId, h.tokens.bob)
  const bobTicketId = bobSettled.ticketId as string

  // Create active plans for alice, bob, and an ownerless plan.
  const alicePlanRes = await h.call(
    '/api/v1/plans/create',
    {
      title: 'Alice Plan',
      summary: 's',
      bodyMarkdown: '# A',
      steps: [{ stepKey: 'S1', title: 'Step', role: 'coder' }],
    },
    h.tokens.alice,
  )
  assert.equal(alicePlanRes.status, 200)
  const alicePlanId = alicePlanRes.body.plan.id as number

  const bobPlanRes = await h.call(
    '/api/v1/plans/create',
    {
      title: 'Bob Plan',
      summary: 's',
      bodyMarkdown: '# B',
      steps: [{ stepKey: 'S1', title: 'Step', role: 'coder' }],
    },
    h.tokens.bob,
  )
  assert.equal(bobPlanRes.status, 200)
  const bobPlanId = bobPlanRes.body.plan.id as number

  const ownerlessPlanRes = await h.call(
    '/api/v1/plans/create',
    {
      title: 'Ownerless Plan',
      summary: 's',
      bodyMarkdown: '# O',
      steps: [{ stepKey: 'S1', title: 'Step', role: 'coder' }],
    },
    h.tokens.alice,
  )
  assert.equal(ownerlessPlanRes.status, 200)
  const ownerlessPlanId = ownerlessPlanRes.body.plan.id as number

  const ownerlessAsk = await h.call(
    '/api/v1/ask',
    { text: 'ownerless task', requestId: 'notify-o1' },
    h.tokens.alice,
  )
  assert.equal(ownerlessAsk.status, 200)
  const ownerlessTicketId = (await follow(h, ownerlessAsk.body.triggerId, h.tokens.alice))
    .ticketId as string

  // Clear initiator on ownerless plan and ownerless ticket to verify fail-closed checks.
  const setupDb = new DatabaseSync(h.dbPath)
  setupDb.prepare("UPDATE plan SET initiator = '' WHERE id = ?").run(ownerlessPlanId)
  setupDb.prepare("UPDATE ticket SET placement = '{}' WHERE id = ?").run(ownerlessTicketId)
  setupDb.close()

  // Non-admin bob is rejected for main, another user's ticket, ownerless ticket, missing ticket,
  // another user's plan, ownerless plan, and non-existent plan.
  const bobMain = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'main' },
      topic: 't',
      title: 'Main',
      body: 'IDOR_MAIN',
      sourceKind: 'scheduled_wakeup',
    },
    h.tokens.bob,
  )
  assert.equal(bobMain.status, 403)

  const bobAliceTicket = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'ticket', ticketId: aliceTicketId },
      topic: 't',
      title: 'Ticket',
      body: 'IDOR_TICKET',
      sourceKind: 'webhook',
    },
    h.tokens.bob,
  )
  assert.equal(bobAliceTicket.status, 403)

  const bobOwnerlessTicket = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'ticket', ticketId: ownerlessTicketId },
      topic: 't',
      title: 'Ticket',
      body: 'IDOR_OWNERLESS_TICKET',
    },
    h.tokens.bob,
  )
  assert.equal(bobOwnerlessTicket.status, 403)

  const bobMissingTicket = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'ticket', ticketId: 'T-missing-999' },
      topic: 't',
      title: 'Ticket',
      body: 'missing',
    },
    h.tokens.bob,
  )
  assert.equal(bobMissingTicket.status, 404)

  const bobAlicePlan = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'plan', planId: alicePlanId },
      topic: 't',
      title: 'Plan',
      body: 'IDOR_PLAN',
      sourceKind: 'mcp_watch',
    },
    h.tokens.bob,
  )
  assert.equal(bobAlicePlan.status, 403)

  const bobOwnerlessPlan = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'plan', planId: ownerlessPlanId },
      topic: 't',
      title: 'Plan',
      body: 'IDOR_OWNERLESS_PLAN',
    },
    h.tokens.bob,
  )
  assert.equal(bobOwnerlessPlan.status, 403)

  const bobMissingPlan = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'plan', planId: 999999 },
      topic: 't',
      title: 'Plan',
      body: 'IDOR_MISSING_PLAN',
    },
    h.tokens.bob,
  )
  assert.equal(bobMissingPlan.status, 403)

  // Verify no notices or ticket inputs were persisted for any rejected call.
  const verifyRejectedDb = new DatabaseSync(h.dbPath)
  const rejectedNotices = verifyRejectedDb
    .prepare('SELECT COUNT(*) AS n FROM session_notice')
    .get() as { n: number }
  const bobInputsOnAliceTicket = verifyRejectedDb
    .prepare(
      "SELECT COUNT(*) AS n FROM input WHERE ticket_id = ? AND (json_extract(item, '$.author') = ? OR item LIKE '%IDOR_TICKET%')",
    )
    .get(aliceTicketId, 'bob') as { n: number }
  verifyRejectedDb.close()
  assert.equal(rejectedNotices.n, 0)
  assert.equal(bobInputsOnAliceTicket.n, 0)

  // Non-admin bob can notify his own active ticket and plan, with sourceKind forced to 'external_api'.
  const bobOwnTicket = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'ticket', ticketId: bobTicketId },
      topic: 'ci',
      title: 'Own Ticket',
      body: 'ok',
      sourceKind: 'webhook',
    },
    h.tokens.bob,
  )
  assert.equal(bobOwnTicket.status, 200)
  assert.equal(bobOwnTicket.body.ok, true)

  const bobOwnPlan = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'plan', planId: bobPlanId },
      topic: 'ci',
      title: 'Own Plan',
      body: 'ok',
      sourceKind: 'scheduled_wakeup',
    },
    h.tokens.bob,
  )
  assert.equal(bobOwnPlan.status, 200)
  assert.equal(bobOwnPlan.body.ok, true)

  // Admin alice can notify main and any active ticket or plan, with sourceKind still forced to 'external_api'.
  const adminMain = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'main' },
      topic: 'ops',
      title: 'Admin Main',
      body: 'ok',
      sourceKind: 'scheduled_wakeup',
    },
    h.tokens.alice,
  )
  assert.equal(adminMain.status, 200)

  const adminBobTicket = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'ticket', ticketId: bobTicketId },
      topic: 'ops',
      title: 'Admin Ticket',
      body: 'ok',
      sourceKind: 'webhook',
    },
    h.tokens.alice,
  )
  assert.equal(adminBobTicket.status, 200)

  const adminBobPlan = await h.call(
    '/api/v1/sessions/notify',
    {
      target: { kind: 'plan', planId: bobPlanId },
      topic: 'ops',
      title: 'Admin Plan',
      body: 'ok',
      sourceKind: 'mcp_watch',
    },
    h.tokens.alice,
  )
  assert.equal(adminBobPlan.status, 200)

  const checkDb = new DatabaseSync(h.dbPath)
  const noticeIds = [
    bobOwnTicket.body.noticeId as string,
    bobOwnPlan.body.noticeId as string,
    adminMain.body.noticeId as string,
    adminBobTicket.body.noticeId as string,
    adminBobPlan.body.noticeId as string,
  ]
  for (const id of noticeIds) {
    const row = checkDb.prepare('SELECT source_kind FROM session_notice WHERE id = ?').get(id) as
      | { source_kind: string }
      | undefined
    assert.equal(row?.source_kind, 'external_api')
  }
  checkDb.close()
  await h.hub.drain()
})

test('updates returns router direct replies for handled_direct triggers and respects after cursor', async (t) => {
  let replyText: string | undefined = 'All systems healthy; no ticket needed.'
  const directSession: MainSession = {
    bind(engine) {
      this._engine = engine
    },
    async route(candidates) {
      for (const c of candidates) {
        if (replyText) this._engine.reply(c.threadId, replyText)
      }
      return candidates.map((c) => ({
        triggerId: c.triggerId,
        decision: 'direct' as const,
        note: 'control_direct',
      }))
    },
  } as MainSession & { _engine: { reply(threadId: string, text: string): unknown } }

  const h = await clientHub(t, { overrides: { mainSession: directSession } })

  const asked = await h.call('/api/v1/ask', { text: 'how are things?', requestId: 'r-direct-1' })
  assert.equal(asked.status, 200)
  const done = await follow(h, asked.body.triggerId)
  assert.equal(done.settled, true)
  assert.equal(done.outcome, 'handled_direct')
  assert.equal(done.ticketId, undefined)
  assert.deepEqual(done.messages, ['All systems healthy; no ticket needed.'])
  assert.ok(done.cursor > 0)

  // Respects `after` cursor on subsequent polls.
  const again = await h.call('/api/v1/updates', {
    ref: asked.body.triggerId,
    after: done.cursor,
    waitMs: 0,
  })
  assert.equal(again.status, 200)
  assert.equal(again.body.settled, true)
  assert.equal(again.body.outcome, 'handled_direct')
  assert.deepEqual(again.body.messages, [])
  assert.equal(again.body.cursor, done.cursor)

  // A handled_direct trigger with no router conversation text still settles cleanly with empty messages.
  replyText = undefined
  const silent = await h.call('/api/v1/ask', { text: 'silent check', requestId: 'r-direct-2' })
  assert.equal(silent.status, 200)
  const silentDone = await follow(h, silent.body.triggerId)
  assert.equal(silentDone.settled, true)
  assert.equal(silentDone.outcome, 'handled_direct')
  assert.deepEqual(silentDone.messages, [])
})

test('reply and reopen return pre-submit activityCursor so updates skips historical activity', async (t) => {
  let run = 0
  const agent = new ScriptedAgent(() => {
    run++
    if (run === 1) {
      return [
        { type: 'tool', name: 'Read' },
        {
          type: 'report',
          status: 'waiting',
          summary: 'Need clarification.',
          question: 'Which file?',
        },
      ]
    }
    if (run === 2) {
      return [
        { type: 'tool', name: 'Edit' },
        { type: 'report', status: 'ready', summary: 'Applied clarification.' },
      ]
    }
    return [
      { type: 'tool', name: 'Bash' },
      { type: 'report', status: 'ready', summary: 'Reopen finished.' },
    ]
  })
  const h = await clientHub(t, { agent })

  const asked = await h.call('/api/v1/ask', { text: 'initial task', requestId: 'r-act-cur-1' })
  assert.equal(asked.status, 200)
  const first = await follow(h, asked.body.triggerId)
  assert.ok(first.ticketId)
  assert.equal(first.phase, 'person/answer')

  const initialMsgs = await h.call('/api/v1/messages', { ticketId: first.ticketId })
  const firstLastActId = (initialMsgs.body.activity as { id: number }[]).at(-1)?.id ?? 0
  assert.ok(firstLastActId > 0)

  const replied = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: 'here is the answer',
    requestId: 'r-act-cur-2',
  })
  assert.equal(replied.status, 200)
  assert.equal(replied.body.activityCursor, firstLastActId)

  await h.hub.drain()

  const afterReplyUpdates = await h.call('/api/v1/updates', {
    ref: first.ticketId,
    after: replied.body.cursor,
    activityAfter: replied.body.activityCursor,
    waitMs: 0,
  })
  assert.equal(afterReplyUpdates.status, 200)
  assert.equal(afterReplyUpdates.body.phase, 'ended')
  const replyActivities = afterReplyUpdates.body.activity as { id: number; text: string }[]
  assert.ok(replyActivities.length >= 1)
  assert.ok(replyActivities.every((a) => a.id > firstLastActId))
  assert.ok(replyActivities.some((a) => a.text.includes('Edit')))
  assert.ok(!replyActivities.some((a) => a.text.includes('Read')))

  const secondLastActId = afterReplyUpdates.body.activityCursor as number
  assert.ok(secondLastActId > firstLastActId)

  const reopened = await h.call('/api/v1/reopen', {
    ticketId: first.ticketId,
    text: 'one more check',
    requestId: 'r-act-cur-3',
  })
  assert.equal(reopened.status, 200)
  assert.equal(reopened.body.activityCursor, secondLastActId)

  await h.hub.drain()

  const afterReopenUpdates = await h.call('/api/v1/updates', {
    ref: first.ticketId,
    after: reopened.body.cursor,
    activityAfter: reopened.body.activityCursor,
    waitMs: 0,
  })
  assert.equal(afterReopenUpdates.status, 200)
  assert.equal(afterReopenUpdates.body.phase, 'ended')
  const reopenActivities = afterReopenUpdates.body.activity as { id: number; text: string }[]
  assert.ok(reopenActivities.length >= 1)
  assert.ok(reopenActivities.every((a) => a.id > secondLastActId))
  assert.ok(reopenActivities.some((a) => a.text.includes('Bash')))
  assert.ok(!reopenActivities.some((a) => a.text.includes('Read') || a.text.includes('Edit')))
})

test('/api/v1/tickets supports phase, project, search, and limit filters with 400 validation and non-admin scoping', async (t) => {
  let first = true
  const agent = new ScriptedAgent(() => {
    if (first) {
      first = false
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'waiting', summary: 'Need input' },
      ]
    }
    return [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', summary: 'Done' },
    ]
  })
  const h = await clientHub(t, { agent })

  const a1 = await h.call('/api/v1/ask', {
    text: 'migrate billing tables',
    scope: 'Backend',
    requestId: 'tf-1',
  })
  const d1 = await follow(h, a1.body.triggerId)

  const a2 = await h.call('/api/v1/ask', {
    text: 'refactor billing webhooks',
    scope: 'Backend',
    requestId: 'tf-2',
  })
  const d2 = await follow(h, a2.body.triggerId)

  const a3 = await h.call('/api/v1/ask', {
    text: 'update landing copy',
    scope: 'Frontend',
    requestId: 'tf-3',
  })
  const d3 = await follow(h, a3.body.triggerId)

  // Filter by exact phase.
  const byPhase = await h.call('/api/v1/tickets', { phase: 'person/answer' })
  assert.equal(byPhase.status, 200)
  assert.deepEqual(
    (byPhase.body.tickets as { id: string }[]).map((x) => x.id),
    [d1.ticketId],
  )

  // Filter by case-insensitive project/scope.
  const byProject = await h.call('/api/v1/tickets', { project: 'frontend' })
  assert.equal(byProject.status, 200)
  assert.deepEqual(
    (byProject.body.tickets as { id: string }[]).map((x) => x.id),
    [d3.ticketId],
  )

  // Filter by case-insensitive search across title/id/shortName.
  const bySearch = await h.call('/api/v1/tickets', { search: 'WEBHOOKS' })
  assert.equal(bySearch.status, 200)
  assert.deepEqual(
    (bySearch.body.tickets as { id: string }[]).map((x) => x.id),
    [d2.ticketId],
  )

  const byIdSearch = await h.call('/api/v1/tickets', { search: d1.ticketId.toLowerCase() })
  assert.equal(byIdSearch.status, 200)
  assert.deepEqual(
    (byIdSearch.body.tickets as { id: string }[]).map((x) => x.id),
    [d1.ticketId],
  )

  // Limit results.
  const limited = await h.call('/api/v1/tickets', { limit: 2 })
  assert.equal(limited.status, 200)
  assert.equal(limited.body.tickets.length, 2)

  // Invalid limit returns HTTP 400.
  for (const bad of [0, -3, 1.5, 'abc']) {
    const res = await h.call('/api/v1/tickets', { limit: bad })
    assert.equal(res.status, 400)
    assert.match(res.body.error, /limit must be a positive integer/)
  }

  // Non-admin scoping still enforced with filters.
  const bobFiltered = await h.call(
    '/api/v1/tickets',
    { phase: 'ended', project: 'backend', search: 'billing', limit: 10 },
    h.tokens.bob,
  )
  assert.equal(bobFiltered.status, 200)
  assert.deepEqual(bobFiltered.body.tickets, [])
})

test('/api/v1/reply validates optional role via parseTaskScheduleArgs and rejects unknown role with 400', async (t) => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: 'Resumed with role' }]
      : [{ type: 'report', status: 'waiting', summary: 'Which role next?' }],
  )
  const h = await clientHub(t, {
    agent,
    overrides: {
      roles: [
        {
          name: 'eng',
          prompt: 'Engineer',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['default'],
          collaboration: 'solo',
        },
        {
          name: 'reviewer',
          prompt: 'Reviewer',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-sonnet-4-5',
          },
          workers: ['default'],
          collaboration: 'solo',
        },
      ],
    },
  })

  const asked = await h.call('/api/v1/ask', {
    text: 'start task',
    role: 'eng',
    requestId: 'rep-role-1',
  })
  const first = await follow(h, asked.body.triggerId)
  assert.equal(first.phase, 'person/answer')

  const badRole = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: 'try invalid role',
    role: 'missing-role',
    requestId: 'rep-role-2',
  })
  assert.equal(badRole.status, 400)
  assert.match(badRole.body.error, /unknown role missing-role/)

  const goodRole = await h.call('/api/v1/reply', {
    ticketId: first.ticketId,
    text: 'hand off to reviewer',
    role: 'reviewer',
    requestId: 'rep-role-3',
  })
  assert.equal(goodRole.status, 200)
  const done = await follow(h, first.ticketId)
  assert.equal(done.phase, 'ended')
})

test('mutating git/PR workspace routes require admin and reject non-admin and readonly_debug tokens', async (t) => {
  const repoDir = tempDir('sa-api-git-auth-')
  execFileSync('git', ['init', '-b', 'main'], { cwd: repoDir, stdio: 'pipe' })
  execFileSync('git', ['config', 'user.name', 'Test User'], { cwd: repoDir, stdio: 'pipe' })
  execFileSync('git', ['config', 'user.email', 'test@example.com'], { cwd: repoDir, stdio: 'pipe' })
  writeFileSync(join(repoDir, 'README.md'), 'hello\n')
  execFileSync('git', ['add', '.'], { cwd: repoDir, stdio: 'pipe' })
  execFileSync('git', ['commit', '-m', 'init'], { cwd: repoDir, stdio: 'pipe' })
  writeFileSync(join(repoDir, 'README.md'), 'hello updated\n')

  const h = await clientHub(t, {
    overrides: {
      projects: [{ name: 'demo', kind: 'local', path: repoDir }],
    },
  })
  const nonAdmin = await h.call('/api/v1/users/add', { login: 'member', admin: false })
  assert.equal(nonAdmin.status, 200)
  const nonAdminToken = nonAdmin.body.token as string

  const debugUser = await h.call('/api/v1/users/add', {
    login: 'dbg-git',
    scope: 'readonly_debug',
  })
  assert.equal(debugUser.status, 200)
  const debugToken = debugUser.body.token as string

  const mutatingCalls: Array<[string, Record<string, unknown>]> = [
    ['/api/v1/fs/git-stage', { path: repoDir, filePaths: ['README.md'] }],
    ['/api/v1/fs/git-unstage', { path: repoDir, filePaths: ['README.md'] }],
    ['/api/v1/fs/git-revert', { path: repoDir, filePath: 'README.md' }],
    ['/api/v1/fs/git-commit', { path: repoDir, message: 'test commit' }],
    ['/api/v1/fs/git-push', { path: repoDir, remote: 'origin', branch: 'main' }],
    ['/api/v1/fs/pr-create', { path: repoDir, title: 'test pr' }],
    ['/api/v1/fs/pr-merge', { path: repoDir, prNumber: 1, method: 'squash' }],
    ['/api/v1/fs/pr-review-reply', { path: repoDir, threadId: 'PRRT_1', body: 'hi' }],
    ['/api/v1/fs/pr-review-resolve', { path: repoDir, threadId: 'PRRT_1', resolved: true }],
  ]

  // 1. Non-admin is blocked with 403 admin only on all mutating routes.
  for (const [route, payload] of mutatingCalls) {
    const res = await h.call(route, payload, nonAdminToken)
    assert.equal(res.status, 403, `expected non-admin 403 on ${route}`)
    assert.equal(res.body.error, 'admin only')
  }

  // 2. readonly_debug is blocked with 403 on all mutating routes AND fs/pr-status / fs/pr-review-threads.
  for (const [route, payload] of [
    ...mutatingCalls,
    ['/api/v1/fs/pr-status', { path: repoDir }] as [string, Record<string, unknown>],
    ['/api/v1/fs/pr-review-threads', { path: repoDir }] as [string, Record<string, unknown>],
  ]) {
    const res = await h.call(route, payload, debugToken)
    assert.equal(res.status, 403, `expected readonly_debug 403 on ${route}`)
  }

  // 3. Non-admin can read fs/pr-status and fs/pr-review-threads for a registered project, but not a custom host path.
  const prStatusMember = await h.call('/api/v1/fs/pr-status', { path: repoDir }, nonAdminToken)
  assert.equal(prStatusMember.status, 200)
  assert.equal(prStatusMember.body.isGitRepo, true)

  const prThreadsMember = await h.call(
    '/api/v1/fs/pr-review-threads',
    { path: repoDir },
    nonAdminToken,
  )
  assert.equal(prThreadsMember.status, 200)
  assert.equal(prThreadsMember.body.isGitRepo, true)

  const outsideDir = tempDir('sa-api-git-outside-')
  const prStatusOutside = await h.call('/api/v1/fs/pr-status', { path: outsideDir }, nonAdminToken)
  assert.equal(prStatusOutside.status, 403)

  const prThreadsOutside = await h.call(
    '/api/v1/fs/pr-review-threads',
    { path: outsideDir },
    nonAdminToken,
  )
  assert.equal(prThreadsOutside.status, 403)

  // 4. Admin can execute mutating git routes (stage + unstage).
  const stageAdmin = await h.call('/api/v1/fs/git-stage', {
    path: repoDir,
    filePaths: ['README.md'],
  })
  assert.equal(stageAdmin.status, 200)
  assert.equal(stageAdmin.body.ok, true)

  const unstageAdmin = await h.call('/api/v1/fs/git-unstage', {
    path: repoDir,
    filePaths: ['README.md'],
  })
  assert.equal(unstageAdmin.status, 200)
  assert.equal(unstageAdmin.body.ok, true)
})

test('fs/git-refs, fs/git-status, and fs/diff support compare scope and plan-scoped non-admin authorization', async (t) => {
  const orchDir = tempDir('sa-api-orch-')
  const extRepo = tempDir('sa-api-ext-repo-')
  const gitEnv = {
    ...process.env,
    GIT_AUTHOR_NAME: 'Test User',
    GIT_AUTHOR_EMAIL: 'test@example.com',
    GIT_COMMITTER_NAME: 'Test User',
    GIT_COMMITTER_EMAIL: 'test@example.com',
  }
  const runGit = (cwd: string, args: string[]) =>
    execFileSync('git', args, { cwd, stdio: 'pipe', env: gitEnv })

  runGit(extRepo, ['init', '-b', 'main'])
  writeFileSync(join(extRepo, 'old.ts'), 'export const oldVal = 1\n')
  runGit(extRepo, ['add', '.'])
  runGit(extRepo, ['commit', '-m', 'init'])
  runGit(extRepo, ['checkout', '-b', 'feat/compare'])
  runGit(extRepo, ['mv', 'old.ts', 'renamed.ts'])
  writeFileSync(join(extRepo, 'added.ts'), 'export const added = true\n')
  runGit(extRepo, ['add', '-A'])
  runGit(extRepo, ['commit', '-m', 'feat compare changes'])
  runGit(extRepo, ['checkout', 'main'])

  const h = await clientHub(t, {
    overrides: {
      projects: [{ name: 'orch', kind: 'local', path: orchDir }],
    },
  })
  const member = await h.call('/api/v1/users/add', { login: 'member', admin: false })
  assert.equal(member.status, 200)
  const memberToken = member.body.token as string
  const other = await h.call('/api/v1/users/add', { login: 'other', admin: false })
  assert.equal(other.status, 200)
  const otherToken = other.body.token as string
  const dbg = await h.call('/api/v1/users/add', { login: 'dbg-refs', scope: 'readonly_debug' })
  assert.equal(dbg.status, 200)
  const dbgToken = dbg.body.token as string

  // Create a plan owned by member whose workspace target authorizes extRepo
  const createdPlan = await h.call(
    '/api/v1/plans/create',
    {
      title: 'Multi-repo compare',
      slug: 'multi-repo-compare',
      project: 'orch',
      steps: [{ stepKey: 'S1', title: 'Review diff' }],
    },
    memberToken,
  )
  assert.equal(createdPlan.status, 200)
  const planId = (createdPlan.body.plan as { id: number }).id
  const targetSave = await h.call('/api/v1/plans/targets/save', {
    planId,
    key: 'ext',
    kind: 'workspace',
    path: extRepo,
  })
  assert.equal(targetSave.status, 200)

  // Admin can inspect extRepo directly without planId
  const adminRefs = await h.call('/api/v1/fs/git-refs', { path: extRepo })
  assert.equal(adminRefs.status, 200)
  assert.equal(adminRefs.body.isGitRepo, true)
  assert.ok((adminRefs.body.localBranches as string[]).includes('feat/compare'))

  const adminStatus = await h.call('/api/v1/fs/git-status', {
    path: extRepo,
    scope: 'compare',
    sourceRef: 'feat/compare',
    targetRef: 'main',
    compareMode: 'three-dot',
  })
  assert.equal(adminStatus.status, 200)
  assert.equal(adminStatus.body.checkedOutBranch, 'main')
  assert.equal(adminStatus.body.sourceRef, 'feat/compare')
  assert.equal(adminStatus.body.targetRef, 'main')
  assert.equal(adminStatus.body.compareMode, 'three-dot')

  const adminDiff = await h.call('/api/v1/fs/diff', {
    path: extRepo,
    filePath: 'renamed.ts',
    oldPath: 'old.ts',
    scope: 'compare',
    sourceRef: 'feat/compare',
    targetRef: 'main',
  })
  assert.equal(adminDiff.status, 200)
  assert.equal(adminDiff.body.status, 'R')
  assert.equal(adminDiff.body.oldPath, 'old.ts')

  // readonly_debug is blocked on fs/git-refs
  const dbgRefs = await h.call('/api/v1/fs/git-refs', { path: orchDir }, dbgToken)
  assert.equal(dbgRefs.status, 403)

  // Non-admin without planId is denied on extRepo
  const deniedRefs = await h.call('/api/v1/fs/git-refs', { path: extRepo }, memberToken)
  assert.equal(deniedRefs.status, 403)
  const deniedStatus = await h.call(
    '/api/v1/fs/git-status',
    { path: extRepo, scope: 'compare', sourceRef: 'feat/compare', targetRef: 'main' },
    memberToken,
  )
  assert.equal(deniedStatus.status, 403)

  // Non-admin with owned planId succeeds on git-refs, git-status, and diff
  const allowedRefs = await h.call('/api/v1/fs/git-refs', { path: extRepo, planId }, memberToken)
  assert.equal(allowedRefs.status, 200)
  assert.ok((allowedRefs.body.localBranches as string[]).includes('feat/compare'))

  const allowedStatus = await h.call(
    '/api/v1/fs/git-status',
    { path: extRepo, scope: 'compare', sourceRef: 'feat/compare', targetRef: 'main', planId },
    memberToken,
  )
  assert.equal(allowedStatus.status, 200)
  assert.ok((allowedStatus.body.files as { path: string }[]).some((f) => f.path === 'added.ts'))

  const allowedDiff = await h.call(
    '/api/v1/fs/diff',
    {
      path: extRepo,
      filePath: 'added.ts',
      scope: 'compare',
      sourceRef: 'feat/compare',
      targetRef: 'main',
      planId,
    },
    memberToken,
  )
  assert.equal(allowedDiff.status, 200)
  assert.match(String(allowedDiff.body.diff), /\+export const added = true/)

  // Another non-admin cannot piggyback on member's planId
  const otherRefs = await h.call('/api/v1/fs/git-refs', { path: extRepo, planId }, otherToken)
  assert.equal(otherRefs.status, 403)
})

test('workspace/github-repos enforces admin authz, GET happy path, limit validation, and 405 on PUT/DELETE', async (t) => {
  const h = await clientHub(t)

  const nonAdmin = await h.call('/api/v1/users/add', { login: 'gh-member', admin: false })
  assert.equal(nonAdmin.status, 200)
  const nonAdminToken = nonAdmin.body.token as string

  const debugUser = await h.call('/api/v1/users/add', {
    login: 'gh-dbg',
    scope: 'readonly_debug',
  })
  assert.equal(debugUser.status, 200)
  const debugToken = debugUser.body.token as string

  // 1. Non-admin gets 403 on both POST and GET
  const nonAdminPost = await h.call('/api/v1/workspace/github-repos', {}, nonAdminToken)
  assert.equal(nonAdminPost.status, 403)
  assert.equal(nonAdminPost.body.error, 'admin only')

  const nonAdminGet = await fetch(`${h.url}/api/v1/workspace/github-repos`, {
    headers: { authorization: `Bearer ${nonAdminToken}` },
  })
  assert.equal(nonAdminGet.status, 403)

  // 2. readonly_debug gets 403 on both POST and GET
  const dbgPost = await h.call('/api/v1/workspace/github-repos', {}, debugToken)
  assert.equal(dbgPost.status, 403)

  const dbgGet = await fetch(`${h.url}/api/v1/workspace/github-repos`, {
    headers: { authorization: `Bearer ${debugToken}` },
  })
  assert.equal(dbgGet.status, 403)

  // 3. PUT and DELETE return 405 Method Not Allowed
  for (const method of ['PUT', 'DELETE']) {
    const res = await fetch(`${h.url}/api/v1/workspace/github-repos`, {
      method,
      headers: { authorization: `Bearer ${h.tokens.alice}` },
    })
    assert.equal(res.status, 405, `expected 405 for ${method}`)
  }

  // 4. Invalid limit returns 400
  const invalidGet = await fetch(`${h.url}/api/v1/workspace/github-repos?limit=0`, {
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(invalidGet.status, 400)

  // 5. GET happy path as admin (including whitespace-only limit treated as omitted)
  // Isolate PATH and GH_CONFIG_DIR so the test never makes live api.github.com requests.
  const emptyBinDir = tempDir('gh-empty-bin-')
  const emptyGhConfigDir = tempDir('gh-empty-config-')
  const prevPath = process.env.PATH
  const prevGhConfigDir = process.env.GH_CONFIG_DIR
  process.env.PATH = emptyBinDir
  process.env.GH_CONFIG_DIR = emptyGhConfigDir
  try {
    const okGet = await fetch(
      `${h.url}/api/v1/workspace/github-repos?limit=${encodeURIComponent('   ')}`,
      {
        headers: { authorization: `Bearer ${h.tokens.alice}` },
      },
    )
    assert.equal(okGet.status, 200)
    const body = (await okGet.json()) as Record<string, unknown>
    assert.equal(body.ghAvailable, false)
    assert.equal(body.ghAuthenticated, false)
    assert.equal(body.truncated, false)
    assert.deepEqual(body.repos, [])
  } finally {
    if (prevPath === undefined) {
      delete process.env.PATH
    } else {
      process.env.PATH = prevPath
    }
    if (prevGhConfigDir === undefined) {
      delete process.env.GH_CONFIG_DIR
    } else {
      process.env.GH_CONFIG_DIR = prevGhConfigDir
    }
  }
})

test('POST /api/v1/inputs/update and /inputs/cancel mutate unconsumed follow-ups atomically and reject bound inputs with 409', async (t) => {
  const launchedSpecs: AssignmentSpec[] = []
  let events!: ExecutorEvents
  let markFirstStarted!: () => void
  const firstStarted = new Promise<void>((r) => (markFirstStarted = r))
  let markSecondStarted!: () => void
  const secondStarted = new Promise<void>((r) => (markSecondStarted = r))
  let firstAssignmentId = ''

  const executor: Executor = {
    attach(ev) {
      events = ev
    },
    launch(spec: AssignmentSpec) {
      launchedSpecs.push(spec)
      events.started(spec.assignmentId, `sess-${spec.assignmentId}`)
      events.accepted(spec.assignmentId)
      if (launchedSpecs.length === 1) {
        firstAssignmentId = spec.assignmentId
        markFirstStarted()
      } else if (launchedSpecs.length === 2) {
        markSecondStarted()
      }
    },
    async cancel() {},
    busy: () => false,
    async idle() {},
    async close() {},
  }

  const h = await clientHub(t, { overrides: { executor } })
  const debugToken = h.hub.users.add('queued-debug', { scope: 'readonly_debug' })

  const asked = await h.call('/api/v1/instruct', {
    text: 'Refactor auth middleware',
    requestId: 'queued-edit-1',
  })
  assert.equal(asked.status, 200)
  await firstStarted
  const ticketId = (await h.call('/api/v1/why', { ref: asked.body.triggerId })).body
    .ticketId as string
  assert.ok(ticketId)

  // Queue two follow-up replies while the active turn is still running.
  const r1 = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Keep legacy /v1/token route',
    requestId: 'queued-reply-1',
  })
  assert.equal(r1.status, 200)
  const r2 = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Typo message to delete',
    requestId: 'queued-reply-2',
  })
  assert.equal(r2.status, 200)

  const msgs = await h.call('/api/v1/messages', { ticketId })
  assert.equal(msgs.status, 200)
  const pending = (
    msgs.body.inputs as Array<{ id: string; text: string; assignmentId?: string }>
  ).filter((i) => i.id.startsWith('input:') && !i.assignmentId)
  assert.equal(pending.length, 2)
  const [firstPending, secondPending] = pending

  // GET requests must be rejected with 405.
  for (const op of ['inputs/update', 'inputs/cancel', 'inputs/redirect']) {
    const getRes = await fetch(`${h.url}/api/v1/${op}?ticketId=${encodeURIComponent(ticketId)}`, {
      headers: { authorization: `Bearer ${h.tokens.alice}` },
    })
    assert.equal(getRes.status, 405, `GET ${op} should return 405`)
  }

  // Non-owner and readonly_debug tokens must be rejected with 403.
  assert.equal(
    (
      await h.call(
        '/api/v1/inputs/update',
        { ticketId, inputId: firstPending.id, text: 'hacked' },
        h.tokens.bob,
      )
    ).status,
    403,
  )
  assert.equal(
    (await h.call('/api/v1/inputs/cancel', { ticketId, inputId: firstPending.id }, h.tokens.bob))
      .status,
    403,
  )
  assert.equal(
    (
      await h.call(
        '/api/v1/inputs/update',
        { ticketId, inputId: firstPending.id, text: 'debug edit' },
        debugToken,
      )
    ).status,
    403,
  )
  assert.equal(
    (await h.call('/api/v1/inputs/cancel', { ticketId, inputId: firstPending.id }, debugToken))
      .status,
    403,
  )

  // Validation and 404 checks.
  assert.equal((await h.call('/api/v1/inputs/update', { ticketId })).status, 400)
  assert.equal(
    (await h.call('/api/v1/inputs/update', { ticketId, inputId: firstPending.id, text: '   ' }))
      .status,
    400,
  )
  assert.equal(
    (await h.call('/api/v1/inputs/update', { ticketId, inputId: 'trigger:1', text: 'nope' }))
      .status,
    400,
  )
  assert.equal(
    (await h.call('/api/v1/inputs/update', { ticketId: 'T-missing', inputId: 1, text: 'x' }))
      .status,
    404,
  )
  assert.equal(
    (await h.call('/api/v1/inputs/cancel', { ticketId, inputId: 'input:999999' })).status,
    404,
  )

  // Edit first pending input and cancel second pending input.
  const updated = await h.call('/api/v1/inputs/update', {
    ticketId,
    inputId: firstPending.id,
    text: 'Keep legacy /v1/token route intact for mobile clients',
  })
  assert.equal(updated.status, 200)
  assert.equal(updated.body.ok, true)
  const updatedInput = (
    updated.body.inputs as Array<{ id: string; text: string; assignmentId?: string }>
  ).find((i) => i.id === firstPending.id)
  assert.equal(updatedInput?.text, 'Keep legacy /v1/token route intact for mobile clients')

  const canceled = await h.call('/api/v1/inputs/cancel', {
    ticketId,
    inputId: secondPending.id,
  })
  assert.equal(canceled.status, 200)
  assert.equal(
    (canceled.body.inputs as Array<{ id: string }>).some((i) => i.id === secondPending.id),
    false,
  )

  // Finish the active turn normally; follow-up should deliver only the edited first input.
  events.report(firstAssignmentId, { status: 'progress', summary: 'First turn done' })
  events.ended(firstAssignmentId, { reason: 'turn_end' })
  await secondStarted

  assert.equal(launchedSpecs.length, 2)
  const followUpSpec = launchedSpecs[1]
  assert.equal(followUpSpec.resumeRef, `sess-${firstAssignmentId}`)
  const followUpTexts = followUpSpec.context.map((item) => item.text)
  assert.ok(followUpTexts.includes('Keep legacy /v1/token route intact for mobile clients'))
  assert.equal(followUpTexts.includes('Typo message to delete'), false)

  // Editing or canceling the now-bound input must fail with 409 INPUT_ALREADY_BOUND.
  const editConflict = await h.call('/api/v1/inputs/update', {
    ticketId,
    inputId: firstPending.id,
    text: 'Too late edit',
  })
  assert.equal(editConflict.status, 409)
  assert.equal(editConflict.body.code, 'INPUT_ALREADY_BOUND')

  const cancelConflict = await h.call('/api/v1/inputs/cancel', {
    ticketId,
    inputId: firstPending.id,
  })
  assert.equal(cancelConflict.status, 409)
  assert.equal(cancelConflict.body.code, 'INPUT_ALREADY_BOUND')

  // Cleanly finish the second turn.
  events.report(followUpSpec.assignmentId, { status: 'ready', summary: 'All done' })
  events.ended(followUpSpec.assignmentId, { reason: 'turn_end' })
  await h.hub.drain()
})

test('POST /api/v1/inputs/redirect cancels active turn without setting ticket_stopped and resumes same session with queued input', async (t) => {
  const launchedSpecs: AssignmentSpec[] = []
  const cancelledIds: string[] = []
  let events!: ExecutorEvents
  let markFirstStarted!: () => void
  const firstStarted = new Promise<void>((r) => (markFirstStarted = r))
  let markSecondStarted!: () => void
  const secondStarted = new Promise<void>((r) => (markSecondStarted = r))

  const executor: Executor = {
    attach(ev) {
      events = ev
    },
    launch(spec: AssignmentSpec) {
      launchedSpecs.push(spec)
      events.started(spec.assignmentId, `sess-${spec.assignmentId}`)
      events.accepted(spec.assignmentId)
      if (launchedSpecs.length === 1) {
        markFirstStarted()
      } else if (launchedSpecs.length === 2) {
        markSecondStarted()
      }
    },
    async cancel(assignmentId: string) {
      cancelledIds.push(assignmentId)
    },
    busy: () => false,
    async idle() {},
    async close() {},
  }

  const h = await clientHub(t, { overrides: { executor } })
  const debugToken = h.hub.users.add('redirect-debug', { scope: 'readonly_debug' })

  const asked = await h.call('/api/v1/instruct', {
    text: 'Update billing service',
    requestId: 'redirect-ask-1',
  })
  assert.equal(asked.status, 200)
  await firstStarted
  const ticketId = (await h.call('/api/v1/why', { ref: asked.body.triggerId })).body
    .ticketId as string
  const firstAssignmentId = launchedSpecs[0].assignmentId

  // No queued inputs yet -> 409 NO_PENDING_INPUTS.
  const emptyRedirect = await h.call('/api/v1/inputs/redirect', { ticketId })
  assert.equal(emptyRedirect.status, 409)
  assert.equal(emptyRedirect.body.code, 'NO_PENDING_INPUTS')

  // Authz checks.
  assert.equal((await h.call('/api/v1/inputs/redirect', { ticketId }, h.tokens.bob)).status, 403)
  assert.equal((await h.call('/api/v1/inputs/redirect', { ticketId }, debugToken)).status, 403)
  assert.equal((await h.call('/api/v1/inputs/redirect', { ticketId: 'T-missing' })).status, 404)

  // Queue a correction while the first turn is running.
  const queued = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Stop editing billing.ts and fix auth.ts instead',
    requestId: 'redirect-reply-1',
  })
  assert.equal(queued.status, 200)

  // Trigger interrupt-and-redirect.
  const redirected = await h.call('/api/v1/inputs/redirect', {
    ticketId,
    reason: 'wrong module',
  })
  assert.equal(redirected.status, 200)
  assert.equal(redirected.body.status, 'redirected')
  await secondStarted

  // First assignment was canceled, ticket was NOT parked in stopped, and second turn resumed the same session.
  assert.deepEqual(cancelledIds, [firstAssignmentId])
  assert.equal(launchedSpecs.length, 2)
  const secondSpec = launchedSpecs[1]
  assert.equal(secondSpec.resumeRef, `sess-${firstAssignmentId}`)
  assert.ok(
    secondSpec.context.some(
      (item) => item.text === 'Stop editing billing.ts and fix auth.ts instead',
    ),
  )
  const view = h.hub.ticket(ticketId)
  assert.equal(view?.phase, 'working')
  assert.notEqual(view?.statusReason, 'stopped')

  // Finish redirected turn and verify ended ticket rejects redirect with 409.
  events.report(secondSpec.assignmentId, { status: 'ready', summary: 'Fixed auth.ts' })
  events.ended(secondSpec.assignmentId, { reason: 'turn_end' })
  await h.hub.drain()
  const endedRedirect = await h.call('/api/v1/inputs/redirect', { ticketId })
  assert.equal(endedRedirect.status, 409)
  assert.equal(endedRedirect.body.code, 'TICKET_ALREADY_ENDED')
})

test('interruptAndRedirect gates fast-lane launch until in-flight cancel completes for the same ticket/sessionRef and normalizes reason', async (t) => {
  const launchedSpecs: AssignmentSpec[] = []
  let events!: ExecutorEvents
  let markFirstStarted!: () => void
  const firstStarted = new Promise<void>((r) => (markFirstStarted = r))
  let markCancelEntered!: () => void
  const cancelEntered = new Promise<void>((r) => (markCancelEntered = r))
  let releaseCancel!: () => void
  const cancelGate = new Promise<void>((r) => (releaseCancel = r))
  let markSecondStarted!: () => void
  const secondStarted = new Promise<void>((r) => (markSecondStarted = r))

  const executor: Executor = {
    attach(ev) {
      events = ev
    },
    launch(spec: AssignmentSpec) {
      launchedSpecs.push(spec)
      events.started(spec.assignmentId, `sess-${spec.assignmentId}`)
      events.accepted(spec.assignmentId)
      if (launchedSpecs.length === 1) markFirstStarted()
      if (launchedSpecs.length === 2) markSecondStarted()
    },
    async cancel() {
      markCancelEntered()
      await cancelGate
    },
    busy: () => false,
    async idle() {},
    async close() {},
  }

  const h = await clientHub(t, { overrides: { executor } })
  const asked = await h.call('/api/v1/instruct', {
    text: 'Initial task',
    requestId: 'gate-ask-1',
  })
  assert.equal(asked.status, 200)
  await firstStarted
  const ticketId = (await h.call('/api/v1/why', { ref: asked.body.triggerId })).body
    .ticketId as string

  const queued = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Redirected instruction',
    requestId: 'gate-reply-1',
  })
  assert.equal(queued.status, 200)

  const longReason = `User Redirect!! ${'x'.repeat(120)}`
  const redirected = await h.call('/api/v1/inputs/redirect', {
    ticketId,
    reason: longReason,
  })
  assert.equal(redirected.status, 200)

  // Wait until cancel is actively in flight, then flush several turns of the event loop.
  await cancelEntered
  for (let i = 0; i < 5; i++) {
    await new Promise<void>((r) => setImmediate(r))
  }
  // Second launch MUST still be gated because cancel has not finished yet.
  assert.equal(launchedSpecs.length, 1)

  // Release cancel -> second launch proceeds immediately with the same resumeRef.
  releaseCancel()
  await secondStarted
  assert.equal(launchedSpecs.length, 2)
  assert.equal(launchedSpecs[1].resumeRef, `sess-${launchedSpecs[0].assignmentId}`)

  // Verify journal reason is normalized and capped at 64 chars.
  const redirectedEntry = h.hub
    .trace(ticketId)
    .entries.find((e) => e.kind === 'ticket.redirected') as
    | { kind: string; data?: { reason?: string } }
    | undefined
  assert.ok(redirectedEntry?.data?.reason)
  assert.ok(redirectedEntry.data.reason.length <= 64)
  assert.match(redirectedEntry.data.reason, /^[a-z0-9._-]+$/)

  events.report(launchedSpecs[1].assignmentId, { status: 'ready', summary: 'Done' })
  events.ended(launchedSpecs[1].assignmentId, { reason: 'turn_end' })
  await h.hub.drain()
})

test('role ticket interruptAndRedirect waits for roleSessions.cancel and role-claimed inputs reject edit/cancel with 409', async (t) => {
  const sentCards: { kind: string; ticketId: string; inputIds?: number[] }[] = []
  let cancelCalled = false
  let releaseCancel!: () => void
  const cancelGate = new Promise<void>((r) => (releaseCancel = r))
  let markCancelEntered!: () => void
  const cancelEntered = new Promise<void>((r) => (markCancelEntered = r))
  let markDispatchStarted!: () => void
  const dispatchStarted = new Promise<void>((r) => (markDispatchStarted = r))
  let releaseDispatch!: () => void
  const dispatchGate = new Promise<void>((r) => (releaseDispatch = r))
  let markFollowupSent!: () => void
  const followupSent = new Promise<void>((r) => (markFollowupSent = r))

  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const h = await clientHub(t, {
    overrides: {
      executor: new Runner({
        agents: { 'w-coder': new ScriptedAgent(() => []) },
        profiles,
        workRoot: tempDbPath() + '.work',
      }),
      roles: [
        {
          name: 'coder',
          prompt: 'Code.',
          model: {
            provider: { name: 'anthropic', kind: 'approved_saas' },
            modelId: 'claude-opus-5-5',
          },
          workers: ['w-coder'],
          collaboration: 'solo',
        },
      ],
      roleSessions: {
        async send(card) {
          sentCards.push(
            card.kind === 'followup'
              ? { kind: card.kind, ticketId: card.ticketId, inputIds: card.inputIds }
              : { kind: card.kind, ticketId: card.ticketId },
          )
          if (card.kind === 'dispatch') {
            markDispatchStarted()
            await dispatchGate
          } else if (card.kind === 'followup') {
            markFollowupSent()
          }
        },
        async cancel() {
          cancelCalled = true
          markCancelEntered()
          await cancelGate
        },
      },
    },
  })

  const asked = await h.call('/api/v1/instruct', {
    text: '@coder investigate the queue bug',
    requestId: 'role-redirect-ask-1',
  })
  assert.equal(asked.status, 200)
  await dispatchStarted
  const ticketId = sentCards[0].ticketId

  // Initial dispatch input is already claimed by runRoleCard: no pending inputs yet,
  // and any initial `input:` row rejects edit/cancel with 409 even when no worker was spawned.
  const afterDispatchInputs = (await h.call('/api/v1/messages', { ticketId })).body.inputs as {
    id: string
    text: string
    assignmentId?: string
  }[]
  assert.equal(
    afterDispatchInputs.some((i) => i.id.startsWith('input:') && !i.assignmentId),
    false,
    'initial dispatch input must be claimed by runRoleCard',
  )
  const initialInputRow = afterDispatchInputs.find((i) => i.id.startsWith('input:'))
  if (initialInputRow) {
    assert.ok(initialInputRow.assignmentId, 'initial dispatch input must expose assignmentId')
    const initEdit = await h.call('/api/v1/inputs/update', {
      ticketId,
      inputId: initialInputRow.id,
      text: 'Should not mutate claimed initial input',
    })
    assert.equal(initEdit.status, 409)
    assert.equal(initEdit.body.code, 'INPUT_ALREADY_BOUND')
    const initCancel = await h.call('/api/v1/inputs/cancel', {
      ticketId,
      inputId: initialInputRow.id,
    })
    assert.equal(initCancel.status, 409)
    assert.equal(initCancel.body.code, 'INPUT_ALREADY_BOUND')
  }

  // Queue a follow-up while dispatch role_card is still running.
  const queued = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Check role session cancel ordering first',
    requestId: 'role-redirect-reply-1',
  })
  assert.equal(queued.status, 200)

  // Before followup role_card runs, the input is still pending (assignmentId omitted) and editable.
  const beforeInputs = (await h.call('/api/v1/messages', { ticketId })).body.inputs as {
    id: string
    text: string
    assignmentId?: string
  }[]
  const pendingInput = beforeInputs.find((i) => i.id.startsWith('input:') && !i.assignmentId)
  assert.ok(pendingInput)
  assert.equal(pendingInput.text, 'Check role session cancel ordering first')

  const edited = await h.call('/api/v1/inputs/update', {
    ticketId,
    inputId: pendingInput.id,
    text: 'Check role session cancel ordering and input claim',
  })
  assert.equal(edited.status, 200)

  // Trigger interruptAndRedirect while dispatch is active; finish dispatch so only cancelGate blocks followup.
  const redirected = await h.call('/api/v1/inputs/redirect', {
    ticketId,
    reason: 'role redirect',
  })
  assert.equal(redirected.status, 200)
  releaseDispatch()
  await cancelEntered
  assert.equal(cancelCalled, true)

  for (let i = 0; i < 5; i++) {
    await new Promise<void>((r) => setImmediate(r))
  }
  // Followup role_card MUST NOT be dispatched while roleSessions.cancel is still in flight.
  assert.equal(
    sentCards.filter((c) => c.kind === 'followup').length,
    0,
    'followup role_card must wait for roleSessions.cancel',
  )

  // Release roleSessions.cancel -> followup role_card is now dispatched and claims the input.
  releaseCancel()
  await followupSent
  await h.hub.drain()

  assert.equal(sentCards.filter((c) => c.kind === 'followup').length, 1)

  // Even though the role replied directly without spawning a worker (no worker assignment_id),
  // the role-claimed input is no longer pending in /messages and rejects edit/cancel/redirect with 409.
  const afterInputs = (await h.call('/api/v1/messages', { ticketId })).body.inputs as {
    id: string
    text: string
    assignmentId?: string
  }[]
  const claimed = afterInputs.find((i) => i.id === pendingInput.id)
  assert.ok(claimed?.assignmentId, 'role-claimed input must expose non-null assignmentId')

  const editConflict = await h.call('/api/v1/inputs/update', {
    ticketId,
    inputId: pendingInput.id,
    text: 'Too late edit',
  })
  assert.equal(editConflict.status, 409)
  assert.equal(editConflict.body.code, 'INPUT_ALREADY_BOUND')

  const cancelConflict = await h.call('/api/v1/inputs/cancel', {
    ticketId,
    inputId: pendingInput.id,
  })
  assert.equal(cancelConflict.status, 409)
  assert.equal(cancelConflict.body.code, 'INPUT_ALREADY_BOUND')

  const redirectConflict = await h.call('/api/v1/inputs/redirect', { ticketId })
  assert.equal(redirectConflict.status, 409)
  assert.equal(redirectConflict.body.code, 'NO_PENDING_INPUTS')
})

test('fs/git-commits, fs/git-status, and fs/diff support commitSha filtering and enforce workspace access rules', async (t) => {
  const repoDir = tempDir('sa-api-git-commits-')
  execFileSync('git', ['init', '-b', 'main'], { cwd: repoDir, stdio: 'pipe' })
  const gitEnv = {
    ...process.env,
    GIT_AUTHOR_NAME: 'Alice',
    GIT_AUTHOR_EMAIL: 'alice@example.com',
    GIT_COMMITTER_NAME: 'Alice',
    GIT_COMMITTER_EMAIL: 'alice@example.com',
  }
  writeFileSync(join(repoDir, 'first.txt'), 'hello\n')
  execFileSync('git', ['add', 'first.txt'], { cwd: repoDir, stdio: 'pipe', env: gitEnv })
  execFileSync('git', ['commit', '-m', 'chore: initial commit'], {
    cwd: repoDir,
    stdio: 'pipe',
    env: gitEnv,
  })
  writeFileSync(join(repoDir, 'second.txt'), 'world\n')
  execFileSync('git', ['add', 'second.txt'], { cwd: repoDir, stdio: 'pipe', env: gitEnv })
  execFileSync('git', ['commit', '-m', 'feat: add second file'], {
    cwd: repoDir,
    stdio: 'pipe',
    env: gitEnv,
  })

  const h = await clientHub(t, {
    overrides: {
      projects: [{ name: 'demo', kind: 'local', path: repoDir }],
    },
  })

  const commitsRes = await h.call('/api/v1/fs/git-commits', {
    path: repoDir,
    limit: 10,
  })
  assert.equal(commitsRes.status, 200)
  assert.equal(commitsRes.body.isGitRepo, true)
  assert.equal(commitsRes.body.commits.length, 2)
  assert.equal(commitsRes.body.commits[0].subject, 'feat: add second file')

  const secondSha = commitsRes.body.commits[0].sha as string
  const statusRes = await h.call('/api/v1/fs/git-status', {
    path: repoDir,
    commitSha: secondSha,
  })
  assert.equal(statusRes.status, 200)
  assert.equal(statusRes.body.commitSha, secondSha)
  assert.deepEqual(
    (statusRes.body.files as Array<{ path: string }>).map((f) => f.path),
    ['second.txt'],
  )

  const diffRes = await h.call('/api/v1/fs/diff', {
    path: repoDir,
    filePath: 'second.txt',
    commitSha: secondSha,
  })
  assert.equal(diffRes.status, 200)
  assert.equal(diffRes.body.commitSha, secondSha)
  assert.match(diffRes.body.diff as string, /\+world/)

  // Invalid commitSha returns 400
  const badStatus = await h.call('/api/v1/fs/git-status', {
    path: repoDir,
    commitSha: '--bad-ref',
  })
  assert.equal(badStatus.status, 400)
})
