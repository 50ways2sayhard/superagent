// The main-session seam: a session whose "LLM" is scripted to call the bound engine
// tools exactly as the real session's route/eval/reply tools do. Covers the shared
// applyDecision path: one decision per trigger, attach, stop, reply dedupe, evalContext.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { openHub } from '../../src/hub/hub.ts'
import { readConversationPage } from '../../src/hub/store/conversation.ts'
import { applyDecision } from '../../src/hub/engine/eval.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import {
  DEFAULT_SETTINGS,
  DEFAULT_TIMING,
  type ProjectConfig,
  type RoleConfig,
} from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import {
  orchestratorExtension,
  orchestratorPromptSections,
} from '../../src/adapters/sessions/main/tools.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { RouteDecision, SessionEngine } from '../../src/hub/session/types.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  defaultClientSources,
  FakeGitHub,
  ScriptedAgent,
  readyWithPr,
  issueComment,
  tempDbPath,
} from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

// A session that answers route() by calling the bound tools, like the LLM session does.
class ToolCallingSession implements MainSession {
  engine!: SessionEngine
  plan: (c: Candidate) => RouteDecision[] = (c) => [{ triggerId: c.triggerId, decision: 'accept' }]
  seen: Candidate[] = []
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    this.seen.push(...candidates)
    for (const c of candidates) this.engine.route(this.plan(c))
    return candidates.map((c) => {
      const d = this.engine.decisionFor(c.triggerId)!
      return {
        triggerId: c.triggerId,
        decision: d.decision,
        ...(d.note ? { note: d.note } : {}),
      } as Route
    })
  }
}

function setup(session: ToolCallingSession, agent?: ScriptedAgent) {
  const dbPath = tempDbPath()
  const github = new FakeGitHub()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: session,
    executor: new Runner({
      agent: agent ?? new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  return { hub, github, db: new DatabaseSync(dbPath) }
}

const ask = (body: string, commentId?: number) => issueComment({ body, commentId })

const decisionCount = (db: DatabaseSync) =>
  (db.prepare('SELECT COUNT(*) n FROM decision').get() as { n: number }).n
const ticketCount = (db: DatabaseSync) =>
  (db.prepare('SELECT COUNT(*) n FROM ticket').get() as { n: number }).n

test('a decision the route tool applied is not applied again by the eval path', async () => {
  const session = new ToolCallingSession()
  const { hub, db } = setup(session)
  hub.receive(ask('@superagent fix the bug'))
  await hub.drain({ untilRunning: true })
  assert.equal(decisionCount(db), 1)
  assert.equal(ticketCount(db), 1)
  assert.equal((db.prepare('SELECT COUNT(*) n FROM assignment').get() as { n: number }).n, 1)
  await hub.close()
})

test('attach subscribes the thread to an existing ticket and feeds it the message', async () => {
  const session = new ToolCallingSession()
  const { hub, db } = setup(session)
  hub.receive(ask('@superagent fix the bug'))
  await hub.drain({ untilRunning: true })
  const ticket = (db.prepare('SELECT id FROM ticket').get() as { id: string }).id
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'attach', ticketId: ticket }]
  // A second human message on another issue explicitly references the ticket.
  hub.receive(issueComment({ issue: 124, body: `@superagent same as ${ticket}` }))
  await hub.drain({ untilRunning: true })
  const t2 = db
    .prepare('SELECT id, disposition FROM trigger ORDER BY received_at DESC LIMIT 1')
    .get() as { id: string; disposition: string }
  assert.equal(t2.disposition, 'attached')
  assert.equal(ticketCount(db), 1)
  assert.ok(
    (
      db
        .prepare('SELECT COUNT(*) n FROM input WHERE ticket_id = ? AND trigger_id = ?')
        .get(ticket, t2.id) as { n: number }
    ).n === 1,
  )
  await hub.close()
})

test('attach to an idle ticket starts a follow-up in the writer session and workspace', async () => {
  const session = new ToolCallingSession()
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'translated planet.txt' },
        ]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'waiting', summary: 'what should I write?' },
        ],
  )
  const { hub, db } = setup(session, agent)
  hub.receive(ask('@superagent describe a planet'))
  await hub.drain()
  const ticket = (db.prepare('SELECT id FROM ticket').get() as { id: string }).id
  assert.equal(hub.tickets()[0].phase, 'person/answer')

  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'attach', ticketId: ticket }]
  hub.receive(
    issueComment({ issue: 124, body: `@superagent now translate it — same as ${ticket}` }),
  )
  await hub.drain()

  assert.equal(agent.starts.length, 2)
  assert.equal(agent.starts[1].resumeRef, 'sess-1')
  assert.equal(
    agent.starts[1].dir,
    agent.starts[0].dir,
    'the follow-up works in the same workspace',
  )
  assert.match(readFileSync(agent.starts[1].contextFile, 'utf8'), /now translate it/)
  assert.equal(
    hub.why(
      (
        db.prepare('SELECT id FROM trigger ORDER BY received_at DESC LIMIT 1').get() as {
          id: string
        }
      ).id,
    ).outcome,
    'attached',
  )
  await hub.close()
})

test('attach to an ended or archived ticket takes it up again instead of dropping the message', async () => {
  const session = new ToolCallingSession()
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'ready', summary: 'translated planet.txt' },
        ]
      : [
          { type: 'text', text: 'x' },
          { type: 'report', status: 'waiting', summary: 'Ready for your call' },
        ],
  )
  const { hub, db } = setup(session, agent)
  hub.receive(ask('@superagent describe a planet'))
  await hub.drain()
  const ticket = (db.prepare('SELECT id FROM ticket').get() as { id: string }).id
  hub.closeTicket(ticket, { login: 'alice', admin: false })
  assert.deepEqual(hub.tickets()[0].ended, { reason: 'closed' })
  assert.equal(hub.archiveTicket(ticket, { login: 'alice', admin: false }, 'done'), 'archived')
  assert.equal(hub.tickets({ includeArchived: true })[0].phase, 'archived')

  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'attach', ticketId: ticket }]
  hub.receive(
    issueComment({ issue: 124, body: `@superagent now translate it — same as ${ticket}` }),
  )
  await hub.drain()

  // The follow-up ran in the resumed session and cleared both ended and archived.
  assert.equal(agent.starts.length, 2)
  assert.equal(agent.starts[1].resumeRef, 'sess-1')
  assert.equal(agent.starts[1].dir, agent.starts[0].dir)
  const kinds = hub.trace(ticket).entries.map((e) => e.kind)
  assert.ok(kinds.indexOf('ticket.archived') < kinds.indexOf('ticket.reopened'), kinds.join(' '))
  assert.equal(hub.tickets()[0].phase, 'ended')
  assert.equal(hub.tickets()[0].archived, null)
  await hub.close()
})

test('route rejects attach to a ticket that does not exist, so the ask can be decided anew', async () => {
  const session = new ToolCallingSession()
  const { hub, db } = setup(session)
  hub.receive(issueComment({ issue: 124, body: '@superagent same as T-nope' }))
  const queued = db.prepare("SELECT id FROM trigger WHERE disposition = 'queued'").get() as {
    id: string
  }
  const r = session.engine.route([{ triggerId: queued.id, decision: 'attach', ticketId: 'T-nope' }])

  assert.deepEqual([r.applied.length, r.rejected.map((x) => x.why)], [0, ['no such ticket']])
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'ignore', note: 'nowhere to attach' }]
  await hub.drain()
  assert.equal(ticketCount(db), 0)
  await hub.close()
})

test('ignore and stop decisions set the disposition, no ticket', async () => {
  const session = new ToolCallingSession()
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'ignore', note: 'not ours' }]
  const { hub, db } = setup(session)
  hub.receive(ask('@superagent whatever'))
  await hub.drain()
  assert.equal(ticketCount(db), 0)
  assert.equal(
    (db.prepare('SELECT disposition FROM trigger').get() as { disposition: string }).disposition,
    'ignore',
  )
  await hub.close()
})

test('a session that decides nothing leaves the trigger queued for a later eval', async () => {
  class Silent implements MainSession {
    engine!: SessionEngine
    bind(e: SessionEngine) {
      this.engine = e
    }
    async route(): Promise<Route[]> {
      return []
    }
  }
  const { hub, db } = setup(new Silent() as unknown as ToolCallingSession)
  hub.receive(ask('@superagent anything'))
  await hub.drain({ untilRunning: true })
  assert.equal(decisionCount(db), 0)
  assert.equal(
    (db.prepare('SELECT disposition FROM trigger').get() as { disposition: string }).disposition,
    'queued',
  )
  await hub.close()
})

test('evalContext serves trigger text, thread window, tickets, rules, policy version', async () => {
  const session = new ToolCallingSession()
  const { hub } = setup(session)
  hub.receive(ask('@superagent first message'))
  await hub.drain({ untilRunning: true })
  const triggerId = session.seen[0].triggerId
  const ctx = session.engine.evalContext(triggerId)
  assert.equal('error' in ctx, false)
  if (!('error' in ctx)) {
    assert.equal(ctx.text, '@superagent first message')
    assert.equal(ctx.strength, 'explicit')
    assert.equal(ctx.actor, 'alice')
    assert.equal(ctx.policyVersion.length, 12)
    assert.ok(ctx.tickets.length === 1)
  }
  await hub.close()
})

test('reply goes through the outbox once per content key', async () => {
  const session = new ToolCallingSession()
  const { hub, github } = setup(session)
  hub.receive(ask('@superagent hi'))
  await hub.drain({ untilRunning: true })
  const _triggerId = session.seen[0].triggerId
  const threadId = session.seen[0].threadId
  const a = session.engine.reply(threadId, 'looks done')
  const b = session.engine.reply(threadId, 'looks done')
  assert.equal(a.id, b.id)
  assert.equal(b.deduped, true)
  await hub.drain()
  // The ack reply plus the session's reply reached GitHub.
  assert.ok(github.comments.some((c) => c.body === 'looks done'))
  assert.equal(github.comments.filter((c) => c.body === 'looks done').length, 1)
  await hub.close()
})

test('when roles are configured, route picks the role (rule > hint > default_role), restricts workers to role.workers, and freezes the ticket in person/answer when the role model is not allowed for the data class', async () => {
  const session = new ToolCallingSession()
  const agent = new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/456'))
  const profiles: ProfileInfo[] = [
    {
      id: 'w-coder',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'w-research',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const roles: RoleConfig[] = [
    {
      name: 'coder',
      prompt: 'code',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'delegate',
    },
    {
      name: 'researcher',
      prompt: 'research',
      model: {
        provider: { name: 'anthropic', kind: 'approved_saas' },
        modelId: 'claude-sonnet-5-5',
      },
      workers: ['w-research'],
      collaboration: 'solo',
    },
    {
      name: 'groq-role',
      prompt: 'fast',
      model: { provider: { name: 'groq', kind: 'any' }, modelId: 'llama' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  ]
  const github = new FakeGitHub()
  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: session,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-research': agent },
      profiles,
      workRoot: tempDbPath() + '.work',
    }),
    settings: {
      ...DEFAULT_SETTINGS,
      defaultRole: 'coder',
      sources: { github: { scopes: { 'acme/secret': 'company' } } },
    },
    roles,
  })
  const db = new DatabaseSync(dbPath)

  // Unknown role is rejected by route().
  hub.receive(ask('@superagent check docs', 101))
  const q1 = db
    .prepare(
      "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
    )
    .get() as { id: string }
  const evalCtx = session.engine.evalContext(q1.id)
  assert.equal('error' in evalCtx, false)
  if (!('error' in evalCtx)) {
    assert.deepEqual(evalCtx.roles, [
      { name: 'coder', collaboration: 'delegate', description: 'code' },
      { name: 'researcher', collaboration: 'solo', description: 'research' },
      { name: 'groq-role', collaboration: 'solo', description: 'fast' },
    ])
  }
  const bad = session.engine.route([{ triggerId: q1.id, decision: 'accept', role: 'unknown' }])
  assert.deepEqual(bad.rejected, [{ triggerId: q1.id, why: 'unknown role' }])

  // Explicit role hint selects researcher and restricts Placement to w-research even though w-coder is first.
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'accept', role: 'researcher' }]
  await hub.drain()
  const t1 = hub.tickets()[0]
  assert.equal(t1.role, 'researcher')
  assert.match(
    hub.trace(t1.id).entries.find((e) => e.kind === 'assignment.launched')?.data.profile,
    /^w-research$/,
  )

  // A company Ticket routed to a role whose model provider is `any` is frozen in person/answer without running any worker.
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'accept', role: 'groq-role' }]
  hub.receive(
    issueComment({ repo: 'acme/secret', body: '@superagent sensitive task', commentId: 102 }),
  )
  await hub.drain()
  const t2 = hub.tickets().find((t) => t.id !== t1.id)!
  assert.equal(t2.role, 'groq-role')
  assert.equal(t2.phase, 'person/answer')
  assert.ok(hub.trace(t2.id).entries.some((e) => e.kind === 'role.unplaced'))
  assert.match(
    github.comments.at(-1)!.body,
    /角色 groq-role 暂时无法承接工单 .*模型服务商不符合当前数据安全级别要求/,
  )
  assert.doesNotMatch(github.comments.at(-1)!.body, /provider_not_allowed/)
  assert.equal(agent.starts.length, 1)

  await hub.close()
})

test('PiMainSession surfaces HTTP 429 model_error instead of swallowing it as queued', async (t) => {
  const srv = createServer((_req, res) => {
    res.writeHead(429, { 'content-type': 'application/json' }).end(
      JSON.stringify({
        error: {
          message: 'Devin: usage limit reached: Your weekly usage quota has been exhausted.',
          type: 'rate_limit_error',
        },
      }),
    )
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))
  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/v1`

  const models = createModels()
  models.setProvider(
    createProvider({
      id: 'stub',
      name: 'stub',
      baseUrl,
      auth: {
        apiKey: { name: 'stub key', resolve: async () => ({ auth: { apiKey: 'test-key' } }) },
      },
      models: [
        {
          id: 'm1',
          name: 'm1',
          api: 'openai-completions',
          provider: 'stub',
          baseUrl,
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 128000,
          maxTokens: 4096,
        } as never,
      ],
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )

  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-429-'))
  const session = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
    settings: { retry: { enabled: false } },
  })
  await session.open()

  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(async () => {
    await hub.close()
  })

  hub.receive(ask('@superagent fix the picker', 901))
  await hub.drain()

  const triggerId = 'github:comment:901'
  const db = new DatabaseSync(dbPath)
  const trig = db
    .prepare('SELECT disposition, reason FROM trigger WHERE id = ?')
    .get(triggerId) as {
    disposition: string
    reason: string | null
  }
  assert.equal(trig.disposition, 'eval_failed')
  assert.equal(trig.reason, 'model_error')

  const why = hub.why(triggerId)
  assert.equal(why.outcome, 'eval_failed')
  assert.equal(why.reason, 'model_error')
  assert.match(why.detail ?? '', /429/)
  assert.match(why.detail ?? '', /usage limit reached/)

  const status = hub.status()
  assert.equal(status.code, 2)
  const gaveUp = status.items.find((i) => i.kind === 'effect_gave_up')
  assert.ok(gaveUp)
  assert.equal(gaveUp.effect, 'eval')
  assert.match(gaveUp.error ?? '', /usage limit reached/)

  const kinds = hub.trace(triggerId).entries.map((e) => e.kind)
  assert.ok(kinds.includes('effect.gave_up'), kinds.join(', '))
  assert.ok(kinds.includes('eval.failed'), kinds.join(', '))
})

test('PiMainSession surfaces no_model and no_decision failures cleanly', async (t) => {
  // Case 1: no_model (empty catalog)
  const dirNoModel = mkdtempSync(join(tmpdir(), 'sa-pi-nomodel-'))
  const s1 = new PiMainSession({
    dir: dirNoModel,
    models: createModels(),
    model: { provider: 'missing', modelId: 'none' },
    cwd: dirNoModel,
  })
  await s1.open()
  const dbPath1 = tempDbPath()
  const h1 = openHub({
    clientSources: defaultClientSources(),
    dbPath: dbPath1,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: s1,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(async () => {
    await h1.close()
  })
  h1.receive(ask('@superagent fix bug', 902))
  await h1.drain()
  const w1 = h1.why('github:comment:902')
  assert.equal(w1.outcome, 'eval_failed')
  assert.equal(w1.reason, 'no_model')

  // Case 2: model answers without calling route tool -> no_decision
  const srv = createServer((_req, res) => {
    res.writeHead(200, { 'content-type': 'text/event-stream' })
    res.write(
      `data: ${JSON.stringify({
        id: 'chatcmpl-1',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [
          {
            index: 0,
            delta: { role: 'assistant', content: 'I will just reply in text.' },
            finish_reason: null,
          },
        ],
      })}\n\n`,
    )
    res.write(
      `data: ${JSON.stringify({
        id: 'chatcmpl-1',
        object: 'chat.completion.chunk',
        created: 1,
        model: 'm1',
        choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
      })}\n\n`,
    )
    res.end('data: [DONE]\n\n')
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))
  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/v1`
  const models = createModels()
  models.setProvider(
    createProvider({
      id: 'stub',
      name: 'stub',
      baseUrl,
      auth: {
        apiKey: { name: 'stub key', resolve: async () => ({ auth: { apiKey: 'test-key' } }) },
      },
      models: [
        {
          id: 'm1',
          name: 'm1',
          api: 'openai-completions',
          provider: 'stub',
          baseUrl,
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 128000,
          maxTokens: 4096,
        } as never,
      ],
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )
  const dirNoDecision = mkdtempSync(join(tmpdir(), 'sa-pi-nodecision-'))
  const s2 = new PiMainSession({
    dir: dirNoDecision,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dirNoDecision,
  })
  await s2.open()
  const h2 = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: s2,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(async () => {
    await h2.close()
  })
  h2.receive(ask('@superagent hello', 903))
  await h2.drain()
  const w2 = h2.why('github:comment:903')
  assert.equal(w2.outcome, 'eval_failed')
  assert.equal(w2.reason, 'no_decision')
})

class InlineRoleSessions implements RoleSessions {
  engine!: RoleEngine
  cards: RoleCard[] = []
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
    this.cards.push(card)
    if (card.kind === 'dispatch') {
      this.engine.spawn(card.ticketId, card.role, { prompt: `Handle ${card.ticketId}` })
    } else if (card.kind === 'followup') {
      const ctx = this.engine.ticketContext(card.ticketId)
      if (!('error' in ctx)) {
        const prev = [...ctx.assignments].reverse().find((a) => a.kind === 'work' && a.accepted)
        if (prev)
          this.engine.steer(card.ticketId, card.role, {
            assignmentId: prev.id,
            text: 'Continue with follow-up',
          })
        else this.engine.spawn(card.ticketId, card.role, { prompt: `Follow up ${card.ticketId}` })
      }
    } else if (card.kind === 'worker_report') {
      const rep = this.engine.readReport(card.reportId)
      if (!('error' in rep)) {
        await this.engine.report(card.ticketId, card.role, {
          status: rep.status as 'ready' | 'waiting' | 'blocked' | 'failed',
          summary: rep.summary,
        })
      }
    }
  }
}

function directRoleSetup(opts?: {
  now?: () => number
  agent?: ScriptedAgent
  roleSessions?: RoleSessions
}) {
  const dbPath = tempDbPath()
  const projectDir = tempDir('sa-direct-proj-')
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
      prompt: 'You are coder.',
      model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
      workers: ['w-coder'],
      collaboration: 'solo',
    },
  ]
  const projects: ProjectConfig[] = [
    {
      name: 'superagent',
      kind: 'local',
      path: projectDir,
      ownerRole: 'coder',
      description: 'SuperAgent control plane and GUI',
    },
  ]
  const session = new ToolCallingSession()
  const roleSessions = opts?.roleSessions ?? new InlineRoleSessions()
  const agent =
    opts?.agent ?? new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'Done.' }])
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    now: opts?.now,
    allowlist: ['alice', 'bob'],
    sources: [
      guiSource({ deliver: () => {} }),
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: session,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent },
      profiles,
      workRoot: tempDbPath() + '.work',
    }),
    settings: { ...DEFAULT_SETTINGS, defaultRole: 'coder' },
    roles,
    projects,
  })
  return { hub, db: new DatabaseSync(dbPath), session, roleSessions, agent, projectDir }
}

const guiInstruct = (
  requestId: string,
  text: string,
  login = 'alice',
  extra: Record<string, unknown> = {},
) => ({
  source: 'gui',
  kind: 'instruct',
  requestId,
  login,
  text,
  ...extra,
})

test('evalContext for direct messages exposes recentTickets ordered by recency and recentConversation, while omitting them on shared-thread mentions', async (t) => {
  let now = 1_700_000_000_000
  const agent = new ScriptedAgent((ctx) => {
    const itemText = readFileSync(ctx.contextFile, 'utf8')
    if (itemText.includes('shimmer')) {
      return [{ type: 'report', status: 'ready', summary: '已调整 shimmer 动画时长' }]
    }
    return [{ type: 'report', status: 'ready', summary: 'Done.' }]
  })
  const { hub, session } = directRoleSetup({ now: () => now, agent })
  t.after(() => hub.close())

  // 1) Archived ticket for alice (should be excluded from recentTickets).
  hub.receive(guiInstruct('req-arch', 'fix old bug @superagent'))
  await hub.drain()
  const archTicket = hub.tickets().find((x) => x.title?.includes('fix old bug'))!
  assert.equal(
    hub.archiveTicket(archTicket.id, { login: 'alice', admin: false }, 'archived'),
    'archived',
  )
  now += 10_000

  // 2) Another user's ticket (bob) should never leak into alice's recentTickets or recentConversation.
  hub.receive(guiInstruct('req-bob', 'bob private task @superagent', 'bob'))
  await hub.drain()
  now += 10_000

  // 3) Older ended ticket for alice.
  hub.receive(guiInstruct('req-dark', 'add dark mode @superagent'))
  await hub.drain()
  const darkTicket = hub.tickets().find((x) => x.title?.includes('add dark mode'))!
  now += 30_000

  // 4) Most recent ended ticket for alice.
  hub.receive(guiInstruct('req-shimmer', '把 shimmer 动画的时长调长 @superagent'))
  await hub.drain()
  const shimmerTicket = hub.tickets().find((x) => x.title?.includes('shimmer'))!
  now += 15_000

  // Direct follow-up message from alice: inspect evalContext before route runs.
  hub.receive(guiInstruct('req-followup', '可不可以把 shimmer 做成参数，方便复用？'))
  const directCtx = session.engine.evalContext('gui:instruct:req-followup')
  assert.equal('error' in directCtx, false)
  if (!('error' in directCtx)) {
    assert.equal(directCtx.addressed, 'direct')
    assert.ok(directCtx.recentTickets)
    assert.deepEqual(
      directCtx.recentTickets.map((x) => x.id),
      [shimmerTicket.id, darkTicket.id],
    )
    const first = directCtx.recentTickets[0]
    assert.equal(first.phase, 'ended')
    assert.equal(first.role, 'coder')
    assert.equal(first.project, 'superagent')
    assert.equal(first.lastActiveAgoSec, 15)
    assert.equal(first.originRequest, '把 shimmer 动画的时长调长 @superagent')
    assert.equal(first.lastOutcome, '已调整 shimmer 动画时长')
    assert.ok(directCtx.recentConversation && directCtx.recentConversation.length > 0)
    assert.equal(
      directCtx.recentConversation.some((m) => m.text.includes('可不可以把 shimmer 做成参数')),
      false,
    )
    assert.equal(
      directCtx.recentConversation.some((m) => m.text.includes('bob private task')),
      false,
    )
    assert.ok(
      directCtx.recentConversation.some(
        (m) => m.speaker === 'role' && m.ticketId === shimmerTicket.id,
      ),
    )
  }
  await hub.drain()

  // Shared-thread mention (addressed: 'mention') must NOT receive recentTickets or recentConversation.
  hub.receive(issueComment({ issue: 200, body: '@superagent check shared issue', commentId: 9901 }))
  const mentionCtx = session.engine.evalContext('github:comment:9901')
  assert.equal('error' in mentionCtx, false)
  if (!('error' in mentionCtx)) {
    assert.equal(mentionCtx.addressed, 'mention')
    assert.equal(mentionCtx.recentTickets, undefined)
    assert.equal(mentionCtx.recentConversation, undefined)
  }
  await hub.drain()
})

test('direct follow-up attach on an ended Role-owned project ticket reopens it, updates conversation ticketId, and resumes the worker session', async (t) => {
  const agent = new ScriptedAgent((ctx) =>
    ctx.resumeRef
      ? [{ type: 'report', status: 'ready', summary: '已将 shimmer 时长抽成可复用参数' }]
      : [{ type: 'report', status: 'ready', summary: '已调整 shimmer 动画时长' }],
  )
  const roleSessions = new InlineRoleSessions()
  const { hub, db, session, projectDir } = directRoleSetup({ agent, roleSessions })
  t.after(() => hub.close())

  hub.receive(guiInstruct('req-s1', '把 shimmer 动画的时长调长 @superagent'))
  await hub.drain()
  assert.equal(ticketCount(db), 1)
  const ticketId = hub.tickets()[0].id
  assert.equal(hub.tickets()[0].phase, 'ended')

  // Next direct message without ticket ID is routed as attach to the ended ticket.
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'attach', ticketId }]
  hub.receive(guiInstruct('req-s2', '可不可以把 shimmer 做成参数，方便复用？'))
  await hub.drain()

  assert.equal(ticketCount(db), 1)
  assert.equal(hub.tickets()[0].phase, 'ended')
  assert.equal(agent.starts.length, 2)
  assert.equal(agent.starts[1].resumeRef, 'sess-1')
  assert.equal(agent.starts[1].dir, resolve(projectDir))
  assert.match(readFileSync(agent.starts[1].contextFile, 'utf8'), /可不可以把 shimmer 做成参数/)
  assert.ok(roleSessions.cards.some((c) => c.kind === 'followup' && c.ticketId === ticketId))
  assert.ok(hub.trace(ticketId).entries.some((e) => e.kind === 'ticket.reopened'))

  const personRow = db
    .prepare("SELECT body FROM conversation WHERE json_extract(body, '$.triggerId') = ?")
    .get('gui:instruct:req-s2') as { body: string } | undefined
  assert.ok(personRow)
  assert.equal(JSON.parse(personRow.body).ticketId, ticketId)
})

test('handbackFrom and fork guards prevent loop-attach and forced attach', async (t) => {
  const { hub, db, session } = directRoleSetup()
  t.after(() => hub.close())

  hub.receive(guiInstruct('req-orig', '初始任务 @superagent'))
  await hub.drain()
  const origTicketId = hub.tickets()[0].id

  // Case 1: handback trigger created by Role handback.
  const hbTrigger = {
    id: `handback:${origTicketId}:hb1`,
    source: 'gui',
    kind: 'message' as const,
    threadId: `handback:${origTicketId}:thread`,
    threadUrl: `superagent://${origTicketId}/handback`,
    guidance: 'GUI work',
    inPlace: true,
    actor: { login: 'alice', human: true },
    addressed: 'direct' as const,
    text: '另一个不相关的任务',
    channel: { source: 'gui', thread: 'gui:req-orig' },
    meta: { handbackFrom: origTicketId, handbackReason: 'out of scope' },
  }
  db.prepare(
    'INSERT INTO trigger (id, thread_id, data, disposition, reason, received_at) VALUES (?, ?, ?, ?, ?, ?)',
  ).run(hbTrigger.id, hbTrigger.threadId, JSON.stringify(hbTrigger), 'queued', null, Date.now())

  const hbCtx = session.engine.evalContext(hbTrigger.id)
  assert.equal('error' in hbCtx, false)
  if (!('error' in hbCtx)) {
    assert.equal(hbCtx.handbackFrom, origTicketId)
    assert.equal(
      (hbCtx.recentTickets ?? []).some((x) => x.id === origTicketId),
      false,
    )
  }

  const routeRes = session.engine.route([
    { triggerId: hbTrigger.id, decision: 'attach', ticketId: origTicketId },
  ])
  assert.deepEqual(routeRes.rejected, [
    { triggerId: hbTrigger.id, why: 'cannot attach back to handback source ticket' },
  ])

  // Even direct applyDecision converts attach-to-handbackFrom into accept (new ticket).
  applyDecision(
    {
      db,
      now: () => Date.now(),
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: {
        ...DEFAULT_TIMING,
        retryBaseMs: 1000,
        retryMaxMs: 5000,
        quotaWaitMs: 5000,
        silentAfterMs: 5000,
        unplacedAfterMs: 5000,
        evalWaitMs: 5000,
        relayWaitMs: 5000,
        relayBatchWindowMs: 0,
        relayMaxDeferMs: 60_000,
        autoArchiveAfterMs: 0,
        maxRetries: 3,
      },
      sources: new Map(),
      mainSession: session,
      executor: {
        profiles: [],
        attach() {},
        launch() {},
        cancel() {},
        busy: () => false,
        idle: async () => {},
        close: async () => {},
      },
    },
    hbTrigger,
    {
      triggerId: hbTrigger.id,
      threadId: hbTrigger.threadId,
      strength: 'explicit',
      actor: 'alice',
      text: hbTrigger.text,
      meta: hbTrigger.meta,
    },
    { decision: 'attach', ticketId: origTicketId },
  )
  assert.equal(ticketCount(db), 2)
  const hbDec = db
    .prepare('SELECT decision, ticket_id FROM decision WHERE trigger_id = ?')
    .get(hbTrigger.id) as {
    decision: string
    ticket_id: string
  }
  assert.equal(hbDec.decision, 'accept')
  assert.notEqual(hbDec.ticket_id, origTicketId)

  // Case 2: fork: true trigger converts attach into accept and exposes fork: true in evalContext.
  hub.receive(guiInstruct('req-fork', '另起炉灶试试', 'alice', { fork: true }))
  const forkCtx = session.engine.evalContext('gui:instruct:req-fork')
  assert.equal('error' in forkCtx, false)
  if (!('error' in forkCtx)) {
    assert.equal(forkCtx.fork, true)
  }
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'attach', ticketId: origTicketId }]
  await hub.drain()
  assert.equal(ticketCount(db), 3)
})

test('evalContext marks working tickets with hasActiveWorker, omits stale lastOutcome, adds agoSec, and supports clean GUI reply+ignore clarification', async (t) => {
  let now = 1_700_100_000_000
  const agent = new ScriptedAgent((ctx) => {
    const itemText = readFileSync(ctx.contextFile, 'utf8')
    if (itemText.includes('shimmer')) {
      return [
        {
          type: 'report',
          status: 'ready',
          summary: '主会话 shimmer 已调慢并提交（commit a0d4241）',
        },
      ]
    }
    return [{ type: 'report', status: 'ready', summary: 'Done.' }]
  })
  const { hub, db, session } = directRoleSetup({ now: () => now, agent })
  t.after(() => hub.close())

  // 1) Ended ticket with an outcome.
  hub.receive(guiInstruct('req-shimmer-done', '调慢 shimmer @superagent'))
  await hub.drain()
  const shimmerId = hub.tickets().find((x) => x.title?.includes('shimmer'))!.id
  now += 20_000

  // 2) Second ticket that previously had a report, then has an active running worker assignment (simulating a working/reopened ticket).
  hub.receive(guiInstruct('req-paste', '给输入框加粘贴图片 @superagent'))
  await hub.drain()
  const pasteId = hub.tickets().find((x) => x.title?.includes('粘贴图片'))!.id
  db.prepare('UPDATE ticket SET ended = NULL WHERE id = ?').run(pasteId)
  db.prepare(
    "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, session_ref, accepted, attempt, created_at) VALUES (?, ?, 'running', 'work', 'implement paste', '[]', NULL, 1, 1, ?)",
  ).run('A-active-paste', pasteId, now)
  now += 10_000

  // 3) Ambiguous bare "commit" arrives from alice.
  hub.receive(guiInstruct('req-bare-commit', 'commit'))
  const ctx = session.engine.evalContext('gui:instruct:req-bare-commit')
  assert.equal('error' in ctx, false)
  if (!('error' in ctx)) {
    const workingEntry = ctx.recentTickets?.find((x) => x.id === pasteId)
    const endedEntry = ctx.recentTickets?.find((x) => x.id === shimmerId)
    assert.ok(workingEntry)
    assert.equal(workingEntry.phase, 'working')
    assert.equal(workingEntry.hasActiveWorker, true)
    assert.equal(workingEntry.lastOutcome, undefined)
    assert.ok(endedEntry)
    assert.equal(endedEntry.phase, 'ended')
    assert.equal(endedEntry.hasActiveWorker, undefined)
    assert.match(endedEntry.lastOutcome ?? '', /a0d4241/)
    assert.ok(ctx.recentConversation && ctx.recentConversation.length > 0)
    assert.ok(ctx.recentConversation.every((m) => typeof m.agoSec === 'number' && m.agoSec >= 0))
  }

  // 4) Router clarifies via reply() on the GUI thread, then ignores the trigger with note "clarify_target".
  const replyRes = session.engine.reply(
    'gui:req-bare-commit',
    `请确认你要 commit 哪张工单：${shimmerId} 已提交，${pasteId} 仍在开发中。`,
  )
  assert.equal(replyRes.deduped, false)
  const routeRes = session.engine.route([
    { triggerId: 'gui:instruct:req-bare-commit', decision: 'ignore', note: 'clarify_target' },
  ])
  assert.deepEqual(routeRes.applied, ['gui:instruct:req-bare-commit'])

  // Conversation should contain ONLY the clean router clarification bubble (no duplicate status:'dropped' fallback).
  const routerRows = db
    .prepare(
      "SELECT body FROM conversation WHERE json_extract(body, '$.speaker') = 'router' AND json_extract(body, '$.triggerId') = ?",
    )
    .all('gui:instruct:req-bare-commit') as { body: string }[]
  assert.equal(routerRows.length, 1)
  const routerBubble = JSON.parse(routerRows[0].body) as { status?: string; text: string }
  assert.equal(routerBubble.status, undefined)
  assert.match(routerBubble.text, /请确认你要 commit 哪张工单/)

  // 5) On alice's next direct message, recentConversation includes the Router clarification; bob does NOT see it.
  now += 5_000
  hub.receive(guiInstruct('req-alice-answer', '不用了，那我就等粘贴图片做完'))
  const aliceCtx = session.engine.evalContext('gui:instruct:req-alice-answer')
  assert.equal('error' in aliceCtx, false)
  if (!('error' in aliceCtx)) {
    const clarifyItem = aliceCtx.recentConversation?.find(
      (m) => m.speaker === 'router' && m.text.includes('请确认你要 commit 哪张工单'),
    )
    assert.ok(clarifyItem)
    assert.equal(clarifyItem.agoSec, 5)
  }

  hub.receive(guiInstruct('req-bob-msg', 'bob message', 'bob'))
  const bobCtx = session.engine.evalContext('gui:instruct:req-bob-msg')
  assert.equal('error' in bobCtx, false)
  if (!('error' in bobCtx)) {
    assert.equal(
      (bobCtx.recentConversation ?? []).some((m) => m.text.includes('请确认你要 commit 哪张工单')),
      false,
    )
  }
})

test('PiMainSession auto-finalizes direct GUI replies when model forgets route(direct) after eval or reply', async (t) => {
  // Turn 1: calls eval(triggerId), then finishes with plain assistant text (no reply/route).
  // Turn 2: calls eval(triggerId) + reply(threadId, ...), then finishes without calling route.
  let callIdx = 0
  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c))
    req.on('end', () => {
      const body = JSON.parse(Buffer.concat(chunks).toString('utf8')) as {
        messages: { role: string; content: unknown }[]
      }
      const lastMsg = body.messages[body.messages.length - 1]
      callIdx++
      res.writeHead(200, { 'content-type': 'text/event-stream' })
      const sendDelta = (delta: Record<string, unknown>, finishReason: string | null = null) => {
        res.write(
          `data: ${JSON.stringify({
            id: `chatcmpl-${callIdx}`,
            object: 'chat.completion.chunk',
            created: 1,
            model: 'm1',
            choices: [{ index: 0, delta, finish_reason: finishReason }],
          })}\n\n`,
        )
      }
      if (lastMsg.role === 'user') {
        const text =
          typeof lastMsg.content === 'string' ? lastMsg.content : JSON.stringify(lastMsg.content)
        const m = text.match(/gui:instruct:[A-Za-z0-9_-]+/)
        const tid = m ? m[0] : 'gui:instruct:req-direct-1'
        sendDelta({
          role: 'assistant',
          tool_calls: [
            {
              index: 0,
              id: `tc-eval-${callIdx}`,
              type: 'function',
              function: { name: 'eval', arguments: JSON.stringify({ triggerId: tid }) },
            },
          ],
        })
        sendDelta({}, 'tool_calls')
      } else if (lastMsg.role === 'tool' && String(lastMsg.content).includes('req-direct-1')) {
        // Plain text answer with NO reply and NO route!
        sendDelta({ role: 'assistant', content: 'Coder 角色当前承接了 2 个工单。' })
        sendDelta({}, 'stop')
      } else if (lastMsg.role === 'tool' && String(lastMsg.content).includes('req-direct-2')) {
        // Calls reply(), then next round stops without calling route!
        sendDelta({
          role: 'assistant',
          tool_calls: [
            {
              index: 0,
              id: `tc-reply-${callIdx}`,
              type: 'function',
              function: {
                name: 'reply',
                arguments: JSON.stringify({
                  threadId: 'gui:req-direct-2',
                  text: '已通过 reply 回复。',
                }),
              },
            },
          ],
        })
        sendDelta({}, 'tool_calls')
      } else {
        sendDelta({ role: 'assistant', content: 'done' })
        sendDelta({}, 'stop')
      }
      res.end('data: [DONE]\n\n')
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))

  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/v1`
  const models = createModels()
  models.setProvider(
    createProvider({
      id: 'stub',
      name: 'stub',
      baseUrl,
      auth: {
        apiKey: { name: 'stub key', resolve: async () => ({ auth: { apiKey: 'test-key' } }) },
      },
      models: [
        {
          id: 'm1',
          name: 'm1',
          api: 'openai-completions',
          provider: 'stub',
          baseUrl,
          input: ['text'],
          reasoning: false,
          cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
          contextWindow: 128000,
          maxTokens: 4096,
        } as never,
      ],
      api: { 'openai-completions': openaiCompletions } as never,
    }),
  )
  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-autodirect-'))
  const session = new PiMainSession({
    dir,
    models,
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
  })
  await session.open()
  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  hub.users.add('alice', { admin: true })
  t.after(async () => {
    await hub.close()
  })

  // Case A: eval + plain text -> auto-replied and settled as handled_direct
  hub.receive(guiInstruct('req-direct-1', 'coder 承接了哪些工作？', 'alice'))
  await hub.drain()
  const w1 = hub.why('gui:instruct:req-direct-1')
  assert.equal(w1.outcome, 'handled_direct')

  // Case B: eval + reply (no route) -> settled as handled_direct without duplicate bubbles
  hub.receive(guiInstruct('req-direct-2', '查看状态', 'alice'))
  await hub.drain()
  const w2 = hub.why('gui:instruct:req-direct-2')
  assert.equal(w2.outcome, 'handled_direct')

  const db = new DatabaseSync(dbPath)
  const conv1 = db
    .prepare(
      "SELECT body FROM conversation WHERE json_extract(body, '$.speaker') = 'router' AND json_extract(body, '$.triggerId') = ?",
    )
    .all('gui:instruct:req-direct-1') as { body: string }[]
  assert.equal(conv1.length, 1)
  assert.equal(
    (JSON.parse(conv1[0].body) as { text: string }).text,
    'Coder 角色当前承接了 2 个工单。',
  )

  const conv2 = db
    .prepare(
      "SELECT body FROM conversation WHERE json_extract(body, '$.speaker') = 'router' AND json_extract(body, '$.triggerId') = ?",
    )
    .all('gui:instruct:req-direct-2') as { body: string }[]
  assert.equal(conv2.length, 1)
  assert.equal((JSON.parse(conv2[0].body) as { text: string }).text, '已通过 reply 回复。')
  db.close()
})

test('the route tool refuses a silent accept on a direct human message until the Router replied and noted the scope', async (t) => {
  const { hub, db, session } = directRoleSetup()
  t.after(() => hub.close())

  const routeTool = (
    orchestratorExtension(session.engine) as unknown as {
      tools: { name: string; execute: (args: unknown) => Promise<{ output: { text: string }[] }> }[]
    }
  ).tools.find((x) => x.name === 'route')!
  const route = async (decisions: RouteDecision[]) =>
    JSON.parse((await routeTool.execute({ decisions })).output[0].text) as {
      applied: string[]
      rejected: { triggerId: string; why: string }[]
    }

  hub.receive(guiInstruct('req-guard', '没问题，继续吧。开始之前先确认下连通性'))
  const triggerId = 'gui:instruct:req-guard'

  // 1) Silent accept: refused, nothing created, and the trigger stays queued for another attempt.
  const silent = await route([{ triggerId, decision: 'accept', note: 'neon 连通性验证' }])
  assert.deepEqual(silent.applied, [])
  assert.equal(silent.rejected.length, 1)
  assert.match(silent.rejected[0].why, /reply\(threadId, text\) first/)
  assert.equal(ticketCount(db), 0)

  // 2) After speaking, an accept without a note is still refused.
  session.engine.reply('gui:req-guard', '我先开一个工单验证 neon 连通性；角色接线等它回来再继续。')
  const said = db
    .prepare(
      "SELECT COUNT(*) n FROM conversation WHERE json_extract(body, '$.speaker') = 'router' AND json_extract(body, '$.triggerId') = ?",
    )
    .get(triggerId) as { n: number }
  assert.equal(said.n, 1)
  const noNote = await route([{ triggerId, decision: 'accept' }])
  assert.deepEqual(noNote.applied, [])
  assert.match(noNote.rejected[0].why, /note/)

  // 3) Replied and noted: applied.
  const ok = await route([{ triggerId, decision: 'accept', note: 'neon 连通性验证' }])
  assert.deepEqual(ok.applied, [triggerId])
  assert.equal(ticketCount(db), 1)

  // 4) A shared-thread mention is not a direct human message, so the guard does not apply.
  hub.receive(issueComment({ issue: 300, body: '@superagent fix the bug', commentId: 9101 }))
  const mention = await route([{ triggerId: 'github:comment:9101', decision: 'accept' }])
  assert.deepEqual(mention.applied, ['github:comment:9101'])
})

test('recentConversation summaries carry id/chars/truncated, and read_message returns the full text only to who may see it', async (t) => {
  const { hub, session } = directRoleSetup()
  t.after(() => hub.close())

  hub.receive(guiInstruct('req-m1', '帮我整理下角色配置'))
  await hub.drain()
  const long = `都改完了。${'还没做的：角色侧接线 scout。'.repeat(20)}要继续就说一声。`
  session.engine.reply('gui:req-m1', long)

  hub.receive(guiInstruct('req-m2', '没问题，继续吧'))
  const ctx = session.engine.evalContext('gui:instruct:req-m2')
  assert.equal('error' in ctx, false)
  if ('error' in ctx) return
  // The newest Router row is the dispatch card; the long reply is the one that gets compacted.
  const item = ctx.recentConversation?.find(
    (m) => m.speaker === 'router' && m.text.includes('都改完了'),
  )
  assert.ok(item)
  assert.equal(item.truncated, true)
  assert.equal(item.chars, long.length)
  assert.ok(item.text.length <= 240)
  // Head+tail truncation (P1) keeps both opening and closing lines while omitting the middle.
  assert.ok(item.text.includes('都改完了'))
  assert.ok(item.text.includes('要继续就说一声'))
  assert.ok(item.text.includes(' … '))
  assert.ok(item.text.length < long.length)

  const full = session.engine.readMessage!({ triggerId: 'gui:instruct:req-m2', id: item.id })
  assert.equal('error' in full, false)
  if ('error' in full) return
  assert.equal(full.text, long)
  assert.equal(full.truncated, undefined)

  hub.receive(guiInstruct('req-m3', 'bob 的问题', 'bob'))
  const denied = session.engine.readMessage!({ triggerId: 'gui:instruct:req-m3', id: item.id })
  assert.ok('error' in denied)
})

test('the Role reads what the Router said the ticket covers', async (t) => {
  const roleSessions = new InlineRoleSessions()
  const { hub, session } = directRoleSetup({ roleSessions })
  t.after(() => hub.close())

  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'accept', note: '验证 neon 连通性' }]
  hub.receive(guiInstruct('req-note', '继续吧，先确认下连通性'))
  await hub.drain()

  const ctx = roleSessions.engine.ticketContext(hub.tickets()[0].id)
  assert.equal('error' in ctx, false)
  if ('error' in ctx) return
  assert.equal(ctx.routerNote, '验证 neon 连通性')
})

test('evalContext recentTickets exposes endedReason and lastFailedReason, and Router prompt warns against auto-attaching closed failures', async (t) => {
  const inline = new InlineRoleSessions()
  let holdFirst = true
  let heldTicketId: string | undefined
  const roleSessions: RoleSessions = {
    bind(e) {
      inline.bind(e)
    },
    async send(card) {
      if (holdFirst && !heldTicketId) {
        heldTicketId = card.ticketId
        return
      }
      await inline.send(card)
    },
  }
  const { hub, session } = directRoleSetup({ roleSessions })
  t.after(() => hub.close())

  // 1) Failed ticket manually closed by user.
  hub.receive(guiInstruct('req-fail-close', '排查 RenderFlex 溢出'))
  await hub.drain()
  const failedId = hub.tickets().find((x) => x.title?.includes('RenderFlex'))!.id
  inline.engine.sessionFailed?.(failedId, 'coder', {
    card: { kind: 'dispatch', ticketId: failedId, role: 'coder' },
    reason: 'model_error',
    detail: 'Grammar tool call "codemode" requires argument "code" to be a string.',
  })
  assert.equal(hub.closeTicket(failedId, { login: 'alice', admin: true }), 'closed')

  // 2) Normally completed ticket.
  holdFirst = false
  hub.receive(guiInstruct('req-normal-ready', '生成 README 草稿'))
  await hub.drain()
  const readyId = hub.tickets().find((x) => x.title?.includes('README'))!.id

  hub.receive(guiInstruct('req-new-report', '控制台抛出了溢出异常，看看咋回事'))
  const ctx = session.engine.evalContext('gui:instruct:req-new-report')
  assert.equal('error' in ctx, false)
  if ('error' in ctx) return
  const failedEntry = ctx.recentTickets?.find((x) => x.id === failedId)
  const readyEntry = ctx.recentTickets?.find((x) => x.id === readyId)
  assert.ok(failedEntry)
  assert.equal(failedEntry.phase, 'ended')
  assert.equal(failedEntry.endedReason, 'closed')
  assert.equal(failedEntry.lastFailedReason, 'model_error')
  assert.match(failedEntry.lastOutcome ?? '', /codemode/)
  assert.ok(readyEntry)
  assert.equal(readyEntry.phase, 'ended')
  assert.equal(readyEntry.endedReason, 'ready')
  assert.equal(readyEntry.lastFailedReason, undefined)

  const promptText = orchestratorPromptSections()
    .stable.map((s) => s.text)
    .join('\n')
  assert.match(promptText, /endedReason:\s*"closed"/)
  assert.match(promptText, /lastFailedReason/)
})

test('quota wait posts immediate notice with retryAt and retryTicket supports fresh and profile switching', async (t) => {
  let now = 1_750_000_000_000
  const retryAt = now + 45 * 60_000
  const retryAtIso = new Date(retryAt).toISOString()
  const primaryAgent = new ScriptedAgent((_ctx, n) =>
    n === 1
      ? [
          { type: 'text', text: 'working' },
          { type: 'error', message: 'usage limit reached', kind: 'quota', retryAt },
        ]
      : [{ type: 'report', status: 'ready', summary: 'Primary completed' }],
  )
  const fallbackAgent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Fallback executor completed' },
  ])
  const profiles: ProfileInfo[] = [
    {
      id: 'claude-primary',
      agent: 'claude',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: [DEFAULT_SETTINGS.defaultClass],
      capabilities: ['tools:write'],
    },
    {
      id: 'codex-fallback',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: [DEFAULT_SETTINGS.defaultClass],
      capabilities: ['tools:write'],
    },
    {
      id: 'review-only',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['review-only-class'],
      capabilities: ['tools:read'],
    },
  ]
  const dbPath = tempDbPath()
  const session = new ToolCallingSession()
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice'],
    clientSources: defaultClientSources(),
    sources: [guiSource({ deliver: () => {} })],
    mainSession: session,
    executor: new Runner({
      agents: { 'claude-primary': primaryAgent, 'codex-fallback': fallbackAgent },
      profiles,
      workRoot: dbPath + '.work',
    }),
    settings: {
      ...DEFAULT_SETTINGS,
      placement: {
        ...DEFAULT_SETTINGS.placement,
        approvedSaas: ['anthropic', 'openai'],
      },
    },
  })
  t.after(() => hub.close())

  hub.receive(guiInstruct('req-quota-direct', 'implement quota banner'))
  await hub.drain()
  const ticketId = hub.tickets()[0].id

  // Quota wait notice is immediately written with the scheduled ISO retryAt and notified: true in journal.
  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const conv = readConversationPage(db, { limit: 50 }).items
  assert.ok(
    conv.some(
      (m) => m.ticketId === ticketId && m.text.includes(retryAtIso) && /quota/i.test(m.text),
    ),
    `expected quota wait notice with ${retryAtIso}, got: ${conv.map((m) => m.text).join(' | ')}`,
  )
  const scheduled = hub
    .trace(ticketId)
    .entries.find((e) => e.kind === 'retry.scheduled' && e.data?.failure === 'quota')
  assert.ok(scheduled, 'expected retry.scheduled journal entry for quota')
  assert.equal(scheduled.data?.notified, true)
  assert.equal(scheduled.data?.at, retryAt)

  // Existence and auth checks run before profile validation so unauthorized callers cannot probe profiles.
  assert.equal(
    hub.retryTicket('T-missing', { login: 'alice', admin: true }, { profile: 'does-not-exist' }),
    'not_found',
  )
  assert.equal(
    hub.retryTicket(ticketId, { login: 'bob', admin: false }, { profile: 'does-not-exist' }),
    'forbidden',
  )

  // Unknown or incompatible profile is rejected before mutating state.
  assert.equal(
    hub.retryTicket(ticketId, { login: 'alice', admin: true }, { profile: 'does-not-exist' }),
    'unknown_profile',
  )
  assert.equal(
    hub.retryTicket(ticketId, { login: 'alice', admin: true }, { profile: 'review-only' }),
    'incompatible_profile',
  )

  // When placement.capability is unset on a ticket, retryTicket falls back to defaultClass (capability class)
  // just like runLaunch, rejecting incompatible profiles without falsely rejecting valid profiles.
  const rawPlacement = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(ticketId) as {
    placement: string
  }
  const placementWithoutCap = JSON.parse(rawPlacement.placement) as Record<string, unknown>
  delete placementWithoutCap.capability
  db.prepare('UPDATE ticket SET placement = ? WHERE id = ?').run(
    JSON.stringify(placementWithoutCap),
    ticketId,
  )
  assert.equal(
    hub.retryTicket(ticketId, { login: 'alice', admin: true }, { profile: 'review-only' }),
    'incompatible_profile',
  )

  // Switching to codex-fallback forces a fresh session (no resumeRef), reuses the original prompt,
  // launches on codex-fallback, and cancels the pending quota retry effect.
  assert.equal(
    hub.retryTicket(ticketId, { login: 'alice', admin: true }, { profile: 'codex-fallback' }),
    'retried',
  )
  await hub.drain()
  assert.equal(primaryAgent.starts.length, 1)
  assert.equal(fallbackAgent.starts.length, 1)
  assert.equal(fallbackAgent.starts[0].resumeRef, undefined)
  assert.match(fallbackAgent.starts[0].prompt, /You are working on ticket/)
  assert.doesNotMatch(fallbackAgent.starts[0].prompt, /Retry requested by user/)
  assert.equal(hub.ticket(ticketId)?.phase, 'ended')

  // Advancing past the original quota retryAt must NOT trigger a duplicate delayed retry.
  now = retryAt + 60_000
  await hub.drain()
  assert.equal(primaryAgent.starts.length, 1)
  assert.equal(fallbackAgent.starts.length, 1)
})

test('fresh retry after follow-up/reopen uses the latest task prompt instead of the initial assignment', async (t) => {
  const now = 1_750_000_000_000
  const agent = new ScriptedAgent((_ctx, n) => {
    if (n === 1) return [{ type: 'report', status: 'ready', summary: 'Initial turn done' }]
    if (n === 2) {
      return [
        { type: 'text', text: 'working on followup' },
        { type: 'error', message: 'env failure on followup', kind: 'environment' },
      ]
    }
    if (n === 3) {
      return [{ type: 'error', message: 'resumed retry also failed', kind: 'environment' }]
    }
    return [{ type: 'report', status: 'ready', summary: 'Followup fresh retry done' }]
  })
  const dbPath = tempDbPath()
  const session = new ToolCallingSession()
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice'],
    clientSources: defaultClientSources(),
    sources: [guiSource({ deliver: () => {} })],
    mainSession: session,
    executor: new Runner({ agents: { default: agent }, workRoot: dbPath + '.work' }),
  })
  t.after(() => hub.close())

  hub.receive(guiInstruct('req-orig-turn', 'initial feature work'))
  await hub.drain()
  const ticketId = hub.tickets()[0].id
  assert.equal(hub.ticket(ticketId)?.phase, 'ended')

  // Reopen with a new follow-up instruction attached to the ended ticket.
  session.plan = (c) => [{ triggerId: c.triggerId, decision: 'attach', ticketId }]
  hub.receive(guiInstruct('req-followup-turn', 'now add unit tests for edge case'))
  await hub.drain()
  assert.equal(agent.starts.length, 2)
  assert.match(agent.starts[1].prompt, /new message\(s\) arrived/)

  // First manual retry (resumed) uses synthetic prompt and fails.
  assert.equal(hub.retryTicket(ticketId, { login: 'alice', admin: true }), 'retried')
  await hub.drain()
  assert.equal(agent.starts.length, 3)
  assert.match(agent.starts[2].prompt, /Retry requested by user/)

  // Fresh retry must reuse the latest follow-up prompt, NOT the initial assignment prompt or synthetic retry prompt.
  assert.equal(
    hub.retryTicket(ticketId, { login: 'alice', admin: true }, { fresh: true }),
    'retried',
  )
  await hub.drain()
  assert.equal(agent.starts.length, 4)
  assert.equal(agent.starts[3].resumeRef, undefined)
  assert.equal(agent.starts[3].prompt.split('\n')[0], agent.starts[1].prompt.split('\n')[0])
  assert.match(agent.starts[3].prompt, /new message\(s\) arrived/)
  assert.doesNotMatch(agent.starts[3].prompt, /Retry requested by user/)
  assert.equal(hub.ticket(ticketId)?.phase, 'ended')
})

test('quota wait guards invalid retryAt, deduplicates repeated notices, and suppresses external replies on integration channels', async (t) => {
  let now = 1_750_000_000_000
  const quotaWaitMs = 60_000
  const expectedFallbackIso = new Date(now + quotaWaitMs).toISOString()
  const delivered: string[] = []
  const agent = new ScriptedAgent((_ctx, n) => {
    if (n === 1) {
      // Invalid out-of-range retryAt must fall back safely without throwing RangeError.
      return [{ type: 'error', message: 'quota exceeded', kind: 'quota', retryAt: Number.NaN }]
    }
    if (n === 2) {
      // Consecutive quota error within the same window must deduplicate the user notice.
      return [
        {
          type: 'error',
          message: 'still over quota',
          kind: 'quota',
          retryAt: now + quotaWaitMs,
        },
      ]
    }
    return [{ type: 'report', status: 'ready', summary: 'Recovered after quota reset' }]
  })
  const dbPath = tempDbPath()
  const integrationSource = {
    name: 'webhook',
    translate(event: { source: string; requestId?: string; text?: string }) {
      const reqId = event.requestId ?? 'wh-1'
      return {
        kind: 'trigger' as const,
        trigger: {
          id: `wh:${reqId}`,
          source: 'webhook',
          kind: 'message' as const,
          threadId: 'webhook:thread-1',
          threadUrl: 'webhook://thread-1',
          actor: { login: 'alice', human: true },
          text: event.text ?? '',
          addressed: 'direct' as const,
          guidance: 'Complete the integration task.',
          channel: {
            source: 'webhook',
            target: 'webhook:thread-1',
            integrationId: 'int-webhook-1',
          },
          meta: { url: 'webhook://thread-1' },
          at: now,
        },
      }
    },
    async send(_address: unknown, body: string) {
      delivered.push(body)
    },
    resolveArtifact: () => null,
  }
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice'],
    clientSources: defaultClientSources(),
    sources: [integrationSource],
    mainSession: new ToolCallingSession(),
    executor: new Runner({ agents: { default: agent }, workRoot: dbPath + '.work' }),
    timing: { quotaWaitMs },
  })
  t.after(() => hub.close())

  hub.receive({
    source: 'webhook',
    requestId: 'quota-int-1',
    text: 'run integration task',
  } as unknown as { source: string })
  await hub.drain()
  const ticketId = hub.tickets()[0].id

  // External integration channel reply is suppressed, while internal conversation still receives the notice.
  assert.equal(
    delivered.some((m) => /quota/i.test(m)),
    false,
    `expected external intermediate quota reply to be suppressed, got: ${delivered.join(' | ')}`,
  )
  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const conv1 = readConversationPage(db, { limit: 50 }).items.filter(
    (m) => m.ticketId === ticketId && /quota/i.test(m.text),
  )
  assert.equal(conv1.length, 1)
  assert.ok(conv1[0].text.includes(expectedFallbackIso))
  const scheduledEntries1 = hub
    .trace(ticketId)
    .entries.filter((e) => e.kind === 'retry.scheduled' && e.data?.failure === 'quota')
  assert.equal(scheduledEntries1.length, 1)
  assert.equal(scheduledEntries1[0].data?.notified, true)
  assert.equal(scheduledEntries1[0].data?.retriedOnFailureSuppressed, true)
  assert.equal(scheduledEntries1[0].data?.at, now + quotaWaitMs)

  // Advance to the fallback retryAt: consecutive quota failure is deduplicated (no second notice).
  now += quotaWaitMs
  await hub.drain()
  assert.equal(agent.starts.length, 2)
  assert.equal(
    delivered.some((m) => /quota/i.test(m)),
    false,
  )
  const conv2 = readConversationPage(db, { limit: 50 }).items.filter(
    (m) => m.ticketId === ticketId && /quota/i.test(m.text),
  )
  assert.equal(conv2.length, 1, 'expected consecutive quota wait notice to be deduplicated')
  const scheduledEntries2 = hub
    .trace(ticketId)
    .entries.filter((e) => e.kind === 'retry.scheduled' && e.data?.failure === 'quota')
  assert.equal(scheduledEntries2.length, 2)
  assert.equal(scheduledEntries2[1].data?.notified, false)
  assert.equal(scheduledEntries2[1].data?.deduplicated, true)
})
