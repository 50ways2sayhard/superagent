// Context inspection: the token-water denominator must come from the model catalog,
// not from model-name guessing. DeepSeek catalog entries are the regression case.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openHub } from '../../src/hub/hub.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { Executor } from '../../src/protocol/assignment.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import { FakeGitHub, issueComment, tempDbPath } from '../support/fakes.ts'

const MODEL_ID = 'deepseek-v4-flash'
const CONTEXT_WINDOW = 1_048_576

const catalog = {
  providers: [
    {
      id: 'local-gateway',
      name: 'local-gateway',
      local: true,
      models: [{ id: MODEL_ID, name: 'DeepSeek V4.1 Flash', contextWindow: CONTEXT_WINDOW }],
    },
  ],
  defaultModel: { provider: 'local-gateway', modelId: MODEL_ID },
}

function noopExecutor(): Executor {
  return {
    attach() {},
    launch() {},
    cancel() {},
    busy: () => false,
    idle: async () => {},
    close: async () => {},
  }
}

function acceptingMainSession(model?: { provider: string; modelId: string }): MainSession {
  return {
    async route(candidates: Candidate[]): Promise<Route[]> {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
    ...(model ? { getModel: () => ({ ...model }) } : {}),
  }
}

test('main session context snapshot uses the catalog contextWindow instead of the 128k fallback', async (t) => {
  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: acceptingMainSession({ provider: 'local-gateway', modelId: MODEL_ID }),
    executor: noopExecutor(),
    modelCatalog: catalog,
  })
  t.after(async () => {
    await hub.close()
  })

  const snapshot = await hub.inspectContext('main')
  assert.ok(snapshot)
  assert.equal(snapshot.contextWindow, CONTEXT_WINDOW)
  assert.equal(
    snapshot.utilizationRatio,
    Number(Math.min(1, snapshot.estimatedTokens / CONTEXT_WINDOW).toFixed(4)),
  )
})

test('ticket role context snapshot uses the catalog contextWindow instead of model-name guessing', async (t) => {
  const roleSessions: RoleSessions = {
    async send() {},
  }
  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: {
      async route(candidates: Candidate[]): Promise<Route[]> {
        return candidates.map((c) => ({
          triggerId: c.triggerId,
          decision: 'accept' as const,
          role: 'coder',
        }))
      },
    },
    roleSessions,
    executor: noopExecutor(),
    roles: [
      {
        name: 'coder',
        prompt: 'Build things.',
        model: { provider: { name: 'local-gateway', kind: 'private' }, modelId: MODEL_ID },
        workers: [],
        collaboration: 'solo',
      },
    ],
    modelCatalog: catalog,
  })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(issueComment({ body: '@superagent investigate context size' }))
  await hub.drain()

  const ticket = hub.tickets()[0]
  assert.ok(ticket)
  const snapshot = await hub.inspectContext(ticket.id)
  assert.ok(snapshot)
  assert.equal(snapshot.role, 'coder')
  assert.equal(snapshot.contextWindow, CONTEXT_WINDOW)
  assert.equal(
    snapshot.utilizationRatio,
    Number(Math.min(1, snapshot.estimatedTokens / CONTEXT_WINDOW).toFixed(4)),
  )
})

test('context snapshot stays conservatively at 128k when the catalog has no entry for the model', async (t) => {
  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: acceptingMainSession({ provider: 'local-gateway', modelId: 'unknown-model' }),
    executor: noopExecutor(),
    modelCatalog: catalog,
  })
  t.after(async () => {
    await hub.close()
  })

  const snapshot = await hub.inspectContext('main')
  assert.ok(snapshot)
  assert.equal(snapshot.contextWindow, 128_000)
})
