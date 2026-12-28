import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { openHub } from '../../src/hub/hub.ts'
import { DEFAULT_SETTINGS } from '../../src/config/defaults.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { AgentEvent, AssignmentContext } from '../../src/adapters/runner/agents/adapter.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  defaultClientSources,
  FakeGitHub,
  AcceptAllMainSession,
  ScriptedAgent,
  issueComment,
  tempDbPath,
} from '../support/fakes.ts'

const PR = 'https://github.com/acme/app/pull/456'
const isReview = (ctx: AssignmentContext) => /Review the pull request/.test(ctx.prompt)

// The author always reports the PR ready; the reviewer answers with the verdicts given, in order.
function pair(verdicts: ('approve' | 'changes')[]) {
  let round = 0
  return new ScriptedAgent((ctx): AgentEvent[] => {
    if (!isReview(ctx))
      return [
        { type: 'text', text: 'x' },
        { type: 'report', status: 'ready', summary: 'Fixed', pr: PR },
      ]
    const verdict = verdicts[round++] ?? 'approve'
    const summary =
      verdict === 'changes' ? `Round ${round}: parse() crashes on empty input` : 'Looks right'
    return [
      { type: 'text', text: 'x' },
      { type: 'report', status: 'ready', verdict, summary },
    ]
  })
}

function setup(agent: ScriptedAgent) {
  const github = new FakeGitHub()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: tempDbPath() + '.work' }),
    settings: { ...DEFAULT_SETTINGS, review: { capability: 'reviewer.readonly', maxRounds: 3 } },
  })
  return { hub, github }
}

test('a ready PR is reviewed before anyone is asked, and an approval hands it to a person', async () => {
  const agent = pair(['approve'])
  const { hub, github } = setup(agent)
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  assert.deepEqual(agent.starts.map(isReview), [false, true])
  assert.equal(agent.starts[1].resumeRef, undefined)
  assert.ok(agent.starts[1].prompt.includes(PR))
  assert.equal(hub.tickets()[0].phase, 'person/review')
  const ready = github.comments.filter((c) => /Ready for review/.test(c.body))
  assert.equal(ready.length, 1)
  assert.match(ready[0].body, /reviewed/i)
  await hub.close()
})

test('requested changes go back to the author in its own session, and the next ready is reviewed again', async () => {
  const agent = pair(['changes', 'approve'])
  const { hub } = setup(agent)
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  assert.deepEqual(agent.starts.map(isReview), [false, true, false, true])
  const authorAgain = agent.starts[2]
  assert.equal(authorAgain.resumeRef, 'sess-1')
  assert.match(readFileSync(authorAgain.contextFile, 'utf8'), /parse\(\) crashes on empty input/)
  assert.equal(hub.tickets()[0].phase, 'person/review')
  await hub.close()
})

test('after three rounds of requested changes a person decides', async () => {
  const agent = pair(['changes', 'changes', 'changes', 'changes'])
  const { hub, github } = setup(agent)
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain()

  assert.equal(agent.starts.filter(isReview).length, 3)
  assert.equal(agent.starts.length, 6)
  assert.equal(hub.tickets()[0].phase, 'person/review')
  assert.match(github.comments.at(-1)!.body, /3 review rounds/)
  assert.match(github.comments.at(-1)!.body, /Round 3: parse\(\) crashes/)
  await hub.close()
})

test('a review that has reported but not yet ended is still work in progress, not waiting on a person', async () => {
  let release!: () => void
  const held = new Promise<void>((r) => (release = r))
  const agent = pair(['changes'])
  const scripted = agent.events.bind(agent)
  agent.events = async function* (h) {
    for await (const e of scripted(h)) yield e
    if (agent.starts.length === 2) await held
  }
  const { hub } = setup(agent)
  hub.receive(issueComment({ body: '@superagent please fix this' }))
  await hub.drain({ untilRunning: true })
  while (
    agent.starts.length < 2 ||
    !hub.trace(hub.tickets()[0].id).entries.some((e) => e.kind === 'review.verdict')
  ) {
    await new Promise((r) => setTimeout(r, 10))
  }

  assert.equal(hub.tickets()[0].phase, 'working')
  release()
  await hub.close()
})

const cliAsk = (requestId: string) => ({
  source: 'cli' as const,
  kind: 'ask' as const,
  requestId,
  login: 'alice',
  text: 'please fix this',
})
const isWrapUp = (ctx: AssignmentContext) => /review approved your work/.test(ctx.prompt)

test('in-place work that ends up as a PR is reviewed like any PR, with no wrap-up turn', async () => {
  const agent = pair(['approve'])
  const { hub } = setup(agent)
  hub.receive(cliAsk('r1'))
  await hub.drain()

  assert.deepEqual(agent.starts.map(isReview), [false, true])
  assert.equal(agent.starts.filter(isWrapUp).length, 0)
  await hub.close()
})

test('an approving review interrupted by a hub restart still hands the work back to the writer to wrap up', async () => {
  const dbPath = tempDbPath()
  let release!: () => void
  const held = new Promise<void>((r) => (release = r))
  const steps = (ctx: AssignmentContext): AgentEvent[] =>
    /Review the changes/.test(ctx.prompt)
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', verdict: 'approve', summary: 'Looks right' },
        ]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: isWrapUp(ctx) ? 'Committed' : 'Wrote it' },
        ]
  const first = new ScriptedAgent(steps)
  const scripted = first.events.bind(first)
  first.events = async function* (h) {
    for await (const e of scripted(h)) yield e
    if (first.starts.length === 2) await held
  }
  const open = (agent: ScriptedAgent) =>
    openHub({
      clientSources: defaultClientSources(),
      dbPath,
      allowlist: ['alice'],
      sources: [],
      mainSession: new AcceptAllMainSession(),
      executor: new Runner({ agent, workRoot: dbPath + '.work' }),
      settings: { ...DEFAULT_SETTINGS, review: { capability: 'reviewer.readonly', maxRounds: 3 } },
    })
  const hub = open(first)
  hub.receive(cliAsk('r2'))
  await hub.drain({ untilRunning: true })
  while (!hub.trace(hub.tickets()[0].id).entries.some((e) => e.kind === 'review.verdict'))
    await new Promise((r) => setTimeout(r, 10))
  await hub.close()
  release()

  // The resumed reviewer only acknowledges the restart; its verdict was already given.
  const second = new ScriptedAgent((ctx) =>
    /hub restarted/.test(ctx.prompt) ? [{ type: 'text', text: 'ok' }] : steps(ctx),
  )
  const again = open(second)
  await again.drain()

  assert.equal(second.starts.filter(isWrapUp).length, 1)
  assert.equal(again.tickets()[0].phase, 'ended')
  await again.close()
})
