import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openHub, type HubOptions } from '../../src/hub/hub.ts'
import {
  FakeGitHub,
  AcceptAllMainSession,
  ScriptedAgent,
  readyWithPr,
  issueComment,
  tempDbPath,
} from '../support/fakes.ts'
import type { AgentAdapter, AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'

function options(
  dbPath: string,
  {
    agent = new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456')),
    github = new FakeGitHub(),
    ...overrides
  }: Partial<Omit<HubOptions, 'executor' | 'sources'>> & {
    agent?: AgentAdapter
    github?: FakeGitHub
  } = {},
): HubOptions {
  return {
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: dbPath + '.work' }),
    ...overrides,
  }
}

test('work received before a restart is carried through after the hub reopens', async () => {
  const dbPath = tempDbPath()
  const first = openHub(options(dbPath))
  first.receive(issueComment({ body: '@superagent please fix this' }))
  await first.close()

  const github = new FakeGitHub()
  const second = openHub(options(dbPath, { github }))
  await second.drain()

  assert.equal(second.tickets()[0].phase, 'person/review')
  assert.ok(github.comments.some((c) => /On it/.test(c.body)))
  assert.ok(github.comments.some((c) => /pull\/456/.test(c.body)))
  await second.close()
})

test('an assignment running when the hub went down is resumed with a recovery note', async () => {
  const dbPath = tempDbPath()
  let release!: () => void
  const hang = new Promise<void>((r) => (release = r))
  const hangingAgent = new ScriptedAgent(() => [])
  hangingAgent.events = async function* (): AsyncIterable<AgentEvent> {
    yield { type: 'text', text: 'thinking...' }
    await hang
  }
  const first = openHub(options(dbPath, { agent: hangingAgent }))
  first.receive(issueComment({ body: '@superagent please fix this' }))
  await first.drain({ untilRunning: true })
  assert.equal(first.tickets()[0].phase, 'working')
  await first.close()
  release()

  const agent = new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456'))
  const second = openHub(options(dbPath, { agent }))
  await second.drain()

  assert.equal(agent.starts.length, 1)
  assert.equal(agent.starts[0].resumeRef, 'sess-1')
  assert.match(agent.starts[0].prompt, /restarted/i)
  assert.equal(second.tickets()[0].phase, 'person/review')
  await second.close()
})

test('an assignment that never got going before the hub went down starts over in a fresh session', async () => {
  const dbPath = tempDbPath()
  let release!: () => void
  const hang = new Promise<void>((r) => (release = r))
  const stuckAgent = new ScriptedAgent(() => [])
  stuckAgent.events = (): AsyncIterable<AgentEvent> => ({
    [Symbol.asyncIterator]() {
      return {
        async next() {
          await hang
          return { value: undefined, done: true }
        },
      }
    },
  })
  const first = openHub(options(dbPath, { agent: stuckAgent }))
  first.receive(issueComment({ body: '@superagent please fix this' }))
  await first.drain({ untilRunning: true })
  await first.close()
  release()

  const agent = new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456'))
  const second = openHub(options(dbPath, { agent }))
  await second.drain()

  assert.equal(agent.starts.length, 1)
  assert.equal(agent.starts[0].resumeRef, undefined)
  assert.match(agent.starts[0].prompt, /You are working on ticket/)
  await second.close()
})
