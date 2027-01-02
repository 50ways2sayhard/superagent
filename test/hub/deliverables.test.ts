// Regression suite for Layer 1 artifact tightening:
// - report.origin tracking & Worker/Role double-write elimination
// - non-ready / review / handback / system exclusion
// - per-ticket convergence (normal vs longLived, rework PR inheritance)
// - legacy DB migration & origin IS NULL fallback
// - cross-ticket PR URL normalization/merging
// - Plan artifactCount consistency & planningTicketId exclusion
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import type { SourceEvent } from '../../src/domain/source.ts'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import { inspector } from '../../src/hub/inspect/index.ts'
import {
  deliverables,
  mergeDeliverablesByPr,
  type DeliverableFilter,
  type DeliverableView,
} from '../../src/hub/inspect/views.ts'
import {
  canPushDeliverableQueryPreFilter,
  insertReport,
  listDeliverableReportRows,
} from '../../src/hub/repos/assignments.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import { insertPlan, upsertPlanArtifact } from '../../src/hub/repos/plans.ts'
import type {
  Candidate,
  MainSession,
  RelayCard,
  Route,
} from '../../src/hub/session/main-session.ts'
import {
  ScriptedPlanSessions,
  type PlanEngine,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import type { Rule } from '../../src/hub/shared/policy.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { ProjectConfig, RoleConfig } from '../../src/config/defaults.ts'
import { planPromptSections } from '../../src/adapters/sessions/plan/plan-tools.ts'
import { rolePromptSections } from '../../src/adapters/sessions/role/role-tools.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import { openStore } from '../../src/hub/store/db.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { cleanReport } from '../../src/protocol/report.ts'
import type { AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'
import { REPORT_INSTRUCTIONS } from '../../src/adapters/runner/agents/cli-agent.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import {
  defaultClientSources,
  FakeGitHub,
  ScriptedAgent,
  issueComment,
  tempDbPath,
} from '../support/fakes.ts'

class ScriptedMainSession implements MainSession {
  engine!: SessionEngine
  routeRole?: string
  attachTicket?: string
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    return candidates.map((c) =>
      this.attachTicket
        ? { triggerId: c.triggerId, decision: 'attach' as const, ticketId: this.attachTicket }
        : {
            triggerId: c.triggerId,
            decision: 'accept' as const,
            ...(this.routeRole ? { role: this.routeRole } : {}),
          },
    )
  }
  async relay(card: RelayCard): Promise<void> {
    const ctx = this.engine.reportContext(card.reportId)
    if (!('error' in ctx)) this.engine.deliver(card.reportId, ctx.summary ?? ctx.status)
  }
}

class ScriptedRoleSessions implements RoleSessions {
  engine!: RoleEngine
  cards: RoleCard[] = []
  handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>
  constructor(handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>) {
    this.handler = handler
  }
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
    this.cards.push(card)
    await this.handler(this.engine, card)
  }
}

const PROFILES: ProfileInfo[] = [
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

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    prompt: 'You write code.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['w-coder'],
    collaboration: 'review',
    maxRework: 1,
  },
  {
    name: 'reviewer',
    prompt: 'You review code.',
    model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
    workers: ['w-rev'],
    collaboration: 'solo',
  },
  {
    name: 'lead',
    prompt: 'You coordinate work.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-5-5' },
    workers: ['w-coder'],
    collaboration: 'delegate',
  },
]

async function startApiServer(hub: ReturnType<typeof openHub>) {
  const clientApiHandlers = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => clientApiHandlers.clientApi(req, res))
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  const port = (srv.address() as AddressInfo).port
  const baseUrl = `http://127.0.0.1:${port}`
  const api = async (
    op: string,
    token: string,
    body?: unknown,
    method: 'GET' | 'POST' = 'POST',
  ) => {
    const url =
      method === 'GET' && body && typeof body === 'object'
        ? `${baseUrl}/api/v1/${op}?${new URLSearchParams(
            Object.entries(body as Record<string, unknown>)
              .filter(([, v]) => v !== undefined)
              .map(([k, v]) => [k, String(v)]),
          ).toString()}`
        : `${baseUrl}/api/v1/${op}`
    const res = await fetch(url, {
      method,
      headers: {
        authorization: `Bearer ${token}`,
        ...(method === 'POST' ? { 'content-type': 'application/json' } : {}),
      },
      ...(method === 'POST' ? { body: JSON.stringify(body ?? {}) } : {}),
    })
    return { status: res.status, data: (await res.json()) as any }
  }
  return { srv, api }
}

const cliAsk = (requestId: string, text: string): SourceEvent =>
  ({ source: 'cli', kind: 'ask', requestId, login: 'alice', text }) as SourceEvent

test('Worker + Role double-write elimination keeps only Role deliverable and blocks leaked Worker deliverable when Role sends summary-only', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-dw-'))
  let now = 1_700_000_000_000
  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  let callCount = 0
  const workerAgent = new ScriptedAgent(() => {
    callCount++
    return [
      { type: 'session', ref: `sess-dw-${callCount}` },
      {
        type: 'report',
        status: 'ready',
        summary: 'Worker finished',
        deliverable: {
          title: `Worker Raw Title #${callCount}`,
          body: `Worker raw body #${callCount}`,
          links: ['https://worker.example/1'],
        },
        pr: 'https://github.com/acme/app/pull/100',
      },
      { type: 'turn_end' },
    ]
  })

  let mode: 'curated' | 'summary_only' = 'curated'
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run task' })
    } else if (card.kind === 'worker_report') {
      if (mode === 'curated') {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Curated summary',
          deliverable: {
            title: 'Role Curated Title',
            body: 'Role curated body',
            links: ['https://role.example/1'],
          },
          pr: 'https://github.com/acme/app/pull/100',
        })
      } else {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Checked internally, nothing user-facing to publish.',
        })
      }
    }
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': workerAgent, 'w-rev': workerAgent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  // Case A: Role curates its own deliverable -> only 1 artifact (Role's)
  hub.receive(issueComment({ body: '@superagent curated task', issue: 1, commentId: 1 }))
  await hub.drain()
  const tCurated = hub.tickets()[0]
  const delivsA = hub.deliverables(tCurated.id)
  assert.equal(delivsA.length, 1)
  assert.equal(delivsA[0].title, 'Role Curated Title')
  assert.equal(delivsA[0].body, 'Role curated body')
  assert.deepEqual(delivsA[0].links, ['https://role.example/1'])
  assert.equal(delivsA[0].pr, 'https://github.com/acme/app/pull/100')

  const rawDb = new DatabaseSync(dbPath, { readOnly: true })
  const originsA = rawDb
    .prepare('SELECT origin FROM report WHERE ticket_id = ? ORDER BY id ASC')
    .all(tCurated.id) as { origin: string | null }[]
  rawDb.close()
  assert.deepEqual(
    originsA.map((r) => r.origin),
    ['worker', 'role'],
  )

  // Case B: Role reports ready with summary-only -> Worker raw deliverable must not leak
  mode = 'summary_only'
  hub.receive(issueComment({ body: '@superagent summary only task', issue: 2, commentId: 2 }))
  await hub.drain()
  const tSummary = hub.tickets().find((x) => x.id !== tCurated.id)!
  assert.deepEqual(hub.deliverables(tSummary.id), [])
})

test('Direct non-role mode preserves worker deliverable and PR', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-direct-'))
  let now = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [
    { type: 'session', ref: 'sess-direct' },
    {
      type: 'report',
      status: 'ready',
      summary: 'Direct fix ready',
      deliverable: {
        title: 'Direct Fix',
        body: 'Patched parser',
        links: ['https://doc.example/direct'],
      },
      pr: 'https://github.com/acme/app/pull/200',
    },
    { type: 'turn_end' },
  ])
  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    executor: new Runner({ agent, workRoot }),
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  hub.receive(cliAsk('direct-1', 'fix parser'))
  await hub.drain()

  const [ticket] = hub.tickets()
  assert.equal(ticket.role, undefined)
  const delivs = hub.deliverables(ticket.id)
  assert.equal(delivs.length, 1)
  assert.equal(delivs[0].title, 'Direct Fix')
  assert.equal(delivs[0].pr, 'https://github.com/acme/app/pull/200')
  assert.deepEqual(delivs[0].links, ['https://doc.example/direct'])
})

test('Status gate excludes progress, waiting, blocked, failed, dropped, and system failure reports until ready arrives', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-status-'))
  let now = 1_700_000_000_000
  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  let step = 0
  const workerAgent = new ScriptedAgent((): AgentEvent[] => {
    step++
    if (step === 1) {
      return [
        { type: 'session', ref: 'sess-st-1' },
        {
          type: 'report',
          status: 'progress',
          summary: 'Working...',
          deliverable: { title: 'Progress Draft', body: 'wip' },
        } as AgentEvent,
        {
          type: 'report',
          status: 'waiting',
          summary: 'Need login',
          deliverable: { title: 'Waiting Handoff', body: 'Please login' },
        },
        { type: 'turn_end' },
      ]
    }
    if (step === 2) {
      return [
        { type: 'session', ref: 'sess-st-2' },
        {
          type: 'report',
          status: 'blocked',
          summary: 'Blocked by env',
          deliverable: { title: 'Blocked Handoff', body: 'Env down' },
        },
        { type: 'turn_end' },
      ]
    }
    if (step === 3) {
      return [
        { type: 'session', ref: 'sess-st-3' },
        {
          type: 'report',
          status: 'dropped',
          summary: 'Nothing to do',
          deliverable: { title: 'Dropped Handoff', body: 'noop' },
        },
        { type: 'turn_end' },
      ]
    }
    return [
      { type: 'session', ref: 'sess-st-4' },
      {
        type: 'report',
        status: 'ready',
        summary: 'All done',
        deliverable: { title: 'Final Artifact', body: 'Verified output' },
      },
      { type: 'turn_end' },
    ]
  })

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' || card.kind === 'followup') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run' })
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      if ('error' in rep) return
      if (rep.status === 'waiting') {
        await engine.report(card.ticketId, card.role, {
          status: 'waiting',
          summary: 'Role waiting',
          deliverable: { title: 'Role Waiting Card', body: 'Waiting for user decision' },
        })
      } else if (rep.status === 'blocked') {
        await engine.report(card.ticketId, card.role, {
          status: 'blocked',
          summary: 'Role blocked',
          deliverable: { title: 'Role Blocked Card', body: 'Blocked' },
        })
      } else if (rep.status === 'dropped') {
        await engine.report(card.ticketId, card.role, {
          status: 'dropped',
          summary: 'Role dropped',
          deliverable: { title: 'Role Dropped Card', body: 'Dropped' },
        })
      } else if (rep.status === 'ready') {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Done',
          deliverable: { title: 'Final Artifact', body: 'Verified output' },
        })
      }
    }
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': workerAgent, 'w-rev': workerAgent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  // Turn 1: progress + waiting -> 0 deliverables
  hub.receive(issueComment({ body: '@superagent start status test', issue: 10, commentId: 1 }))
  await hub.drain()
  const [ticket] = hub.tickets()
  assert.deepEqual(hub.deliverables(ticket.id), [])

  // Turn 2: blocked -> still 0 deliverables
  main.attachTicket = ticket.id
  hub.receive(issueComment({ body: '@superagent retry after block', issue: 10, commentId: 2 }))
  await hub.drain()
  assert.deepEqual(hub.deliverables(ticket.id), [])

  // Turn 3: ready -> 1 deliverable (only the ready one)
  step = 3 // advance past dropped into ready
  hub.receive(issueComment({ body: '@superagent finish now', issue: 10, commentId: 3 }))
  await hub.drain()
  const finalDelivs = hub.deliverables(ticket.id)
  assert.equal(finalDelivs.length, 1)
  assert.equal(finalDelivs[0].title, 'Final Artifact')

  // Separate ticket hitting environment error (origin = 'system') -> excluded
  const envFailAgent = new ScriptedAgent(() => [
    { type: 'error', message: 'API key invalid', kind: 'environment' },
  ])
  const hub2 = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    executor: new Runner({
      agent: envFailAgent,
      workRoot: mkdtempSync(join(tmpdir(), 'sa-deliv-env-')),
    }),
    now: () => (now += 1000),
  })
  t.after(() => hub2.close())
  hub2.receive(cliAsk('env-1', 'do work'))
  await hub2.drain()
  assert.deepEqual(hub2.deliverables(), [])
})

test('Review reports and Role handback deliverables are excluded from deliverables', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-rev-hb-'))
  let now = 1_700_000_000_000
  const main = new ScriptedMainSession()
  main.routeRole = 'coder'

  const coderAgent = new ScriptedAgent(() => [
    { type: 'session', ref: 'sess-coder' },
    {
      type: 'report',
      status: 'ready',
      summary: 'Opened PR',
      deliverable: { title: 'Coder Worker Report', body: 'worker impl' },
      pr: 'https://github.com/acme/app/pull/300',
    },
    { type: 'turn_end' },
  ])
  const revAgent = new ScriptedAgent(() => [
    { type: 'session', ref: 'sess-rev' },
    {
      type: 'report',
      status: 'ready',
      verdict: 'approve',
      summary: 'LGTM',
      deliverable: { title: 'Internal Review Report', body: 'Reviewed everything' },
    },
    { type: 'turn_end' },
  ])

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Implement PR' })
    } else if (card.kind === 'review_request') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Review PR' })
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      if ('error' in rep) return
      if (card.role === 'reviewer') {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          verdict: 'approve',
          summary: 'LGTM',
          deliverable: { title: 'Reviewer Verdict Doc', body: 'Should be excluded' },
        })
      } else {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'PR ready & reviewed',
          deliverable: { title: 'PR #300 Ready', body: 'Final approved PR' },
          pr: 'https://github.com/acme/app/pull/300',
        })
      }
    } else if (card.kind === 'followup') {
      engine.handback(card.ticketId, card.role, {
        reason: 'Config change handback',
        deliverable: { title: 'Handback Config Spec', body: 'model: gpt-5.5' },
      })
    }
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [
      githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: new FakeGitHub() }),
    ],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': coderAgent, 'w-rev': revAgent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  hub.receive(issueComment({ body: '@superagent implement feature', issue: 30, commentId: 1 }))
  await hub.drain()
  const [ticket] = hub.tickets()
  const afterReview = hub.deliverables(ticket.id)
  assert.equal(afterReview.length, 1)
  assert.equal(afterReview[0].title, 'PR #300 Ready')
  assert.equal(afterReview[0].pr, 'https://github.com/acme/app/pull/300')

  // Trigger handback with deliverable on follow-up -> handback report must NOT enter deliverables
  main.attachTicket = ticket.id
  hub.receive(
    issueComment({ body: '@superagent also update @coder config', issue: 30, commentId: 2 }),
  )
  await hub.drain()
  const afterHandback = hub.deliverables(ticket.id)
  assert.equal(afterHandback.length, 1)
  assert.equal(afterHandback[0].title, 'PR #300 Ready')
})

test('Per-ticket convergence: normal tickets converge to newest deliverable and inherit PR, while longLived keeps each run', async (t) => {
  // 1. Normal ticket convergence across 3 turns
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-conv-'))
  let now = 1_700_000_000_000
  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  let workerTurn = 0
  const workerAgent = new ScriptedAgent(() => {
    workerTurn++
    return [
      { type: 'session', ref: `sess-conv-${workerTurn}` },
      { type: 'report', status: 'ready', summary: `worker turn ${workerTurn}` },
      { type: 'turn_end' },
    ]
  })

  let roleTurn = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' || card.kind === 'followup') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run turn' })
    } else if (card.kind === 'worker_report') {
      roleTurn++
      if (roleTurn === 1) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'v1 ready',
          deliverable: {
            title: 'Deliverable v1',
            body: 'Initial version',
            links: ['https://doc.example/v1'],
          },
          pr: 'https://github.com/acme/app/pull/55',
        })
      } else if (roleTurn === 2) {
        // Summary-only follow-up -> preserves v1 deliverable + PR
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Checked follow-up question, no doc change needed.',
        })
      } else if (roleTurn === 3) {
        // Rework deliverable without pr -> returns v2 inheriting Turn 1's PR
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'v2 rework ready',
          deliverable: { title: 'Deliverable v2', body: 'Reworked version' },
        })
      }
    }
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': workerAgent, 'w-rev': workerAgent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  const { srv, api } = await startApiServer(hub)
  t.after(() => srv.close())
  const token = hub.users.add('alice', { admin: true })

  await api('ask', token, { requestId: 'conv-1', text: 'Build feature' })
  await hub.drain()
  const [ticket] = hub.tickets()

  let delivs = hub.deliverables(ticket.id)
  assert.equal(delivs.length, 1)
  assert.equal(delivs[0].title, 'Deliverable v1')
  assert.equal(delivs[0].pr, 'https://github.com/acme/app/pull/55')

  // Turn 2: reopen & summary-only reply -> still shows v1 + PR
  await api('reopen', token, { ticketId: ticket.id })
  await api('reply', token, {
    requestId: 'conv-2',
    ticketId: ticket.id,
    text: 'just checking status',
  })
  await hub.drain()
  delivs = hub.deliverables(ticket.id)
  assert.equal(delivs.length, 1)
  assert.equal(delivs[0].title, 'Deliverable v1')
  assert.equal(delivs[0].pr, 'https://github.com/acme/app/pull/55')

  // Turn 3: reopen & rework deliverable without PR -> shows v2 and inherits PR #55
  await api('reopen', token, { ticketId: ticket.id })
  await api('reply', token, {
    requestId: 'conv-3',
    ticketId: ticket.id,
    text: 'update deliverable',
  })
  await hub.drain()
  delivs = hub.deliverables(ticket.id)
  assert.equal(delivs.length, 1)
  assert.equal(delivs[0].title, 'Deliverable v2')
  assert.equal(delivs[0].body, 'Reworked version')
  assert.equal(delivs[0].pr, 'https://github.com/acme/app/pull/55')

  // 2. longLived ticket keeps both run deliverables while dropping worker duplicates within each run
  let llRun = 0
  const llAgent = new ScriptedAgent((ctx) => {
    if (ctx.prompt.includes('rule watch')) {
      llRun++
      return [
        { type: 'session', ref: `sess-ll-${llRun}` },
        {
          type: 'report',
          status: 'ready',
          summary: `Worker watch #${llRun}`,
          deliverable: { title: `Worker Watch #${llRun}`, body: 'raw' },
        },
        { type: 'turn_end' },
      ]
    }
    const idx = ctx.prompt.includes('emit-2') ? 2 : 1
    return [
      { type: 'session', ref: `sess-trig-${idx}` },
      {
        type: 'report',
        status: 'ready',
        summary: `triggered ${idx}`,
        emit: [{ key: `k${idx}`, topic: 'watch', text: `watch ${idx}` }],
      },
      { type: 'turn_end' },
    ]
  })

  let llRoleRun = 0
  const llRoles = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' || card.kind === 'followup') {
      const prompt =
        card.role === 'lead'
          ? 'rule watch'
          : card.ticketId === llHub.tickets()[0]?.id
            ? 'emit-1'
            : 'emit-2'
      engine.spawn(card.ticketId, card.role, { prompt })
    } else if (card.kind === 'worker_report') {
      if (card.role !== 'lead') {
        await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'emitted' })
        return
      }
      llRoleRun++
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: `Digest #${llRoleRun}`,
        deliverable: { title: `Digest #${llRoleRun}`, body: `Findings #${llRoleRun}` },
      })
    }
  })

  const rules: Rule[] = [
    {
      id: 'watch',
      instruction: 'rule watch',
      match: { source: 'internal', topic: 'watch' },
      owner: 'alice',
      role: 'lead',
      mode: 'auto',
      ticket: 'long_lived',
    },
  ]
  const llHub = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions: llRoles,
    executor: new Runner({
      agents: { 'w-coder': llAgent, 'w-rev': llAgent },
      profiles: PROFILES,
      workRoot: mkdtempSync(join(tmpdir(), 'sa-deliv-ll-')),
    }),
    roles: ROLES,
    rules,
    now: () => (now += 1000),
  })
  t.after(() => llHub.close())

  llHub.receive(cliAsk('ll-ask-1', 'emit-1'))
  await llHub.drain()
  llHub.receive(cliAsk('ll-ask-2', 'emit-2'))
  await llHub.drain()

  const llTicket = llHub.tickets().find((x) => x.role === 'lead')!
  const llDelivs = llHub.deliverables(llTicket.id)
  assert.equal(llDelivs.length, 2)
  assert.deepEqual(
    llDelivs.map((d) => d.title),
    ['Digest #2', 'Digest #1'],
  )
})

test('Legacy DB migration adds report.origin idempotently and handles origin IS NULL rows cleanly', async (t) => {
  const dbPath = tempDbPath()
  const raw = new DatabaseSync(dbPath)
  raw.exec(`
    CREATE TABLE ticket (
      id TEXT PRIMARY KEY,
      short_name TEXT NOT NULL,
      mandate TEXT NOT NULL,
      channel TEXT NOT NULL,
      follows TEXT NOT NULL DEFAULT '[]',
      ended TEXT,
      archived TEXT,
      phase TEXT,
      placement TEXT,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE assignment (
      id TEXT PRIMARY KEY,
      ticket_id TEXT NOT NULL,
      status TEXT NOT NULL,
      role TEXT NOT NULL DEFAULT 'work',
      prompt TEXT NOT NULL,
      context TEXT NOT NULL DEFAULT '[]',
      session_ref TEXT,
      accepted INTEGER NOT NULL DEFAULT 0,
      attempt INTEGER NOT NULL DEFAULT 1,
      failure TEXT,
      ended_reason TEXT,
      created_at INTEGER NOT NULL
    );
    CREATE TABLE report (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      ticket_id TEXT NOT NULL,
      assignment_id TEXT NOT NULL,
      status TEXT NOT NULL,
      data TEXT NOT NULL,
      at INTEGER NOT NULL
    );
    CREATE TABLE hub_state (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );
  `)

  const insertTicket = raw.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES (?, ?, ?, ?, ?, ?)',
  )
  const insertAssign = raw.prepare(
    "INSERT INTO assignment (id, ticket_id, status, role, prompt, created_at) VALUES (?, ?, 'ended', ?, 'p', ?)",
  )
  const insertRep = raw.prepare(
    'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
  )

  const rolePlacement = JSON.stringify({ role: 'coder', source: 'gui', initiator: 'alice' })
  const emptyMandate = JSON.stringify({})

  // T1: waiting deliverable + review deliverable + handback deliverable + same-assignment Worker & Role ready pair
  insertTicket.run(
    'T-1',
    'legacy-1',
    emptyMandate,
    JSON.stringify({ source: 'gui' }),
    rolePlacement,
    100,
  )
  insertAssign.run('A-1-work', 'T-1', 'work', 100)
  insertAssign.run('A-1-rev', 'T-1', 'review', 150)
  insertRep.run(
    'T-1',
    'A-1-work',
    'waiting',
    JSON.stringify({ status: 'waiting', deliverable: { title: 'Waiting', body: 'no' } }),
    110,
  )
  insertRep.run(
    'T-1',
    'A-1-work',
    'ready',
    JSON.stringify({ status: 'ready', deliverable: { title: 'Worker Raw', body: 'raw' } }),
    120,
  )
  insertRep.run(
    'T-1',
    'A-1-work',
    'ready',
    JSON.stringify({ status: 'ready', deliverable: { title: 'Role T1 Final', body: 'final' } }),
    130,
  )
  insertRep.run(
    'T-1',
    'A-1-rev',
    'ready',
    JSON.stringify({
      status: 'ready',
      verdict: 'approve',
      deliverable: { title: 'Review', body: 'rev' },
    }),
    160,
  )
  insertRep.run(
    'T-1',
    'A-handback-abc123',
    'ready',
    JSON.stringify({ status: 'ready', deliverable: { title: 'Handback', body: 'hb' } }),
    170,
  )

  // T2: earlier assignment A-2a vs newer rework assignment A-2b
  insertTicket.run(
    'T-2',
    'legacy-2',
    emptyMandate,
    JSON.stringify({ source: 'gui' }),
    rolePlacement,
    200,
  )
  insertAssign.run('A-2a', 'T-2', 'work', 200)
  insertAssign.run('A-2b', 'T-2', 'work', 250)
  insertRep.run(
    'T-2',
    'A-2a',
    'ready',
    JSON.stringify({ status: 'ready', deliverable: { title: 'Worker 2a', body: 'w2a' } }),
    210,
  )
  insertRep.run(
    'T-2',
    'A-2a',
    'ready',
    JSON.stringify({ status: 'ready', deliverable: { title: 'Role 2a', body: 'r2a' } }),
    220,
  )
  insertRep.run(
    'T-2',
    'A-2b',
    'ready',
    JSON.stringify({ status: 'ready', deliverable: { title: 'Role 2b Final', body: 'r2b' } }),
    260,
  )

  // T3: same-assignment Worker deliverable superseded by Role summary-only ready report -> must NOT leak Worker
  insertTicket.run(
    'T-3',
    'legacy-3',
    emptyMandate,
    JSON.stringify({ source: 'gui' }),
    rolePlacement,
    300,
  )
  insertAssign.run('A-3', 'T-3', 'work', 300)
  insertRep.run(
    'T-3',
    'A-3',
    'ready',
    JSON.stringify({
      status: 'ready',
      deliverable: { title: 'Leaked Worker', body: 'should stay hidden' },
    }),
    310,
  )
  insertRep.run(
    'T-3',
    'A-3',
    'ready',
    JSON.stringify({ status: 'ready', summary: 'Summary only from Role' }),
    320,
  )
  raw.close()

  // Open via openStore twice to verify migration & idempotency
  const db1 = openStore(dbPath)
  const cols = db1.prepare('PRAGMA table_info(report)').all() as { name: string }[]
  assert.ok(cols.some((c) => c.name === 'origin'))
  db1.close()

  const db2 = openStore(dbPath)
  t.after(() => db2.close())

  const insp = inspector({ db: db2, now: () => 1000 })
  const out = insp.deliverables()
  assert.equal(out.length, 2)
  assert.deepEqual(
    out.map((d) => ({ ticketId: d.ticketId, title: d.title })),
    [
      { ticketId: 'T-2', title: 'Role 2b Final' },
      { ticketId: 'T-1', title: 'Role T1 Final' },
    ],
  )
  assert.deepEqual(insp.deliverables('T-3'), [])
})

test('Cross-ticket PR URL normalization merges shared PR/MR items globally and in Plan detail while preserving single-ticket view', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-pr-'))
  let now = 1_700_000_000_000
  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  let n = 0
  const agent = new ScriptedAgent(() => {
    n++
    return [
      { type: 'session', ref: `sess-pr-${n}` },
      { type: 'report', status: 'ready', summary: `worker ${n}` },
      { type: 'turn_end' },
    ]
  })

  let roleIdx = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run' })
    } else if (card.kind === 'worker_report') {
      roleIdx++
      if (roleIdx === 1) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'MR initial',
          deliverable: {
            title: 'MR Initial Deliverable',
            body: 'Older MR body',
            links: ['https://doc.example/1'],
          },
          pr: 'https://git.example.com/g/r/-/merge_requests/2537',
        })
      } else {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'MR rework',
          deliverable: {
            title: 'MR Rework Deliverable',
            body: 'Newer MR body',
            links: ['https://doc.example/2', 'https://doc.example/1'],
          },
          pr: 'https://GIT.EXAMPLE.COM/g/r/-/merge_requests/2537/diffs?view=inline#note_1',
        })
      }
    }
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-rev': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  const { srv, api } = await startApiServer(hub)
  t.after(() => srv.close())
  const token = hub.users.add('alice', { admin: true })

  const created = await api('plans/create', token, {
    title: 'Shared MR Plan',
    slug: 'shared-mr',
    summary: 'Test PR merge',
    bodyMarkdown: '# Design',
    steps: [
      { stepKey: 'S1', title: 'First pass', role: 'lead' },
      { stepKey: 'S2', title: 'Second pass', role: 'lead', dependsOn: ['S1'] },
    ],
  })
  assert.equal(created.status, 200)
  const planId = created.data.plan.id as number

  await api('plans/execute', token, { planId, mode: 'auto' })
  await hub.drain()

  const detail = await api('plans/detail', token, { planId }, 'GET')
  const steps = detail.data.plan.steps as { stepKey: string; ticketId: string }[]
  const olderTicketId = steps.find((s) => s.stepKey === 'S1')!.ticketId
  const newerTicketId = steps.find((s) => s.stepKey === 'S2')!.ticketId

  // Single-ticket deliverables(olderTicketId) still returns olderTicket's deliverable
  const olderOnly = hub.deliverables(olderTicketId)
  assert.equal(olderOnly.length, 1)
  assert.equal(olderOnly[0].title, 'MR Initial Deliverable')

  // Global deliverables() merges both into 1 (newer metadata + unioned links)
  const globalOut = hub.deliverables()
  assert.equal(globalOut.length, 1)
  assert.equal(globalOut[0].ticketId, newerTicketId)
  assert.equal(globalOut[0].title, 'MR Rework Deliverable')
  assert.equal(globalOut[0].body, 'Newer MR body')
  assert.deepEqual(globalOut[0].links, ['https://doc.example/2', 'https://doc.example/1'])

  // Plan detail also merges S1 + S2 shared PR (summary + plan doc + 1 merged PR = 3)
  assert.equal(detail.data.plan.artifactCount, 3)
  assert.equal(detail.data.plan.artifacts.length, 3)
})

test('Plan artifactCount equals detail.artifacts.length across lifecycle, excludes planningTicketId deliverable and waiting steps, and sorts execution artifacts newest-first', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-plan-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-deliv-proj-'))
  const projects: ProjectConfig[] = [
    { name: 'demo', kind: 'local', path: projDir, ownerRole: 'lead' },
  ]
  let now = 1_700_000_000_000
  const main = new ScriptedMainSession()

  let workerN = 0
  const agent = new ScriptedAgent(() => {
    workerN++
    return [
      { type: 'session', ref: `sess-plan-${workerN}` },
      {
        type: 'report',
        status: 'ready',
        summary: `worker ${workerN}`,
        deliverable: { title: `Worker Step ${workerN}`, body: 'raw' },
      },
      { type: 'turn_end' },
    ]
  })

  let s4HoldWaiting = true
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      if (engine.ticketMode?.(card.ticketId) === 'plan') {
        engine.updatePlan!(card.ticketId, card.role, {
          title: 'Artifact Consistency Plan',
          slug: 'artifact-consistency',
          summary: 'Plan summary',
          bodyMarkdown: '# Blueprint\n\nDetailed steps.',
        })
        engine.setPlanSteps!(card.ticketId, card.role, {
          steps: [
            { stepKey: 'S1', title: 'Step 1 PR', role: 'lead' },
            { stepKey: 'S2', title: 'Step 2 Same PR', role: 'lead', dependsOn: ['S1'] },
            { stepKey: 'S3', title: 'Step 3 Doc', role: 'lead', dependsOn: ['S2'] },
            { stepKey: 'S4', title: 'Step 4 Gated', role: 'lead', dependsOn: ['S3'] },
          ],
        })
        engine.submitPlan!(card.ticketId, card.role)
        // Planning ticket itself also reports a deliverable -> must NOT duplicate Plan doc in artifacts
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Plan submitted',
          deliverable: {
            title: 'Planning Ticket Deliverable',
            body: 'Should be excluded from plan artifacts',
          },
        })
        return
      }
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step' })
    } else if (card.kind === 'followup') {
      s4HoldWaiting = false
      engine.spawn(card.ticketId, card.role, { prompt: 'Resume S4' })
    } else if (card.kind === 'worker_report') {
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      const inputText = ctx.inputs.find((i) => i.source === 'gui')?.text ?? ''
      if (inputText.includes('Step S1:')) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S1 done',
          deliverable: {
            title: 'S1 PR v1',
            body: 'First PR pass',
            links: ['https://example.com/s1'],
          },
          pr: 'https://github.com/acme/app/pull/2537',
        })
      } else if (inputText.includes('Step S2:')) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S2 done',
          deliverable: {
            title: 'S2 PR v2',
            body: 'Updated PR pass',
            links: ['https://example.com/s2'],
          },
          pr: 'https://github.com/acme/app/pull/2537/files?w=1',
        })
      } else if (inputText.includes('Step S3:')) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S3 done',
          deliverable: { title: 'S3 Architecture Note', body: 'Note body' },
        })
      } else if (inputText.includes('Step S4:')) {
        if (s4HoldWaiting) {
          await engine.report(card.ticketId, card.role, {
            status: 'waiting',
            summary: 'Waiting for sign-off',
            deliverable: { title: 'S4 Waiting Card', body: 'Do not show while waiting' },
          })
        } else {
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            summary: 'S4 done',
            deliverable: { title: 'S4 Final Signoff', body: 'Completed S4' },
          })
        }
      }
    }
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-rev': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    projects,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  const { srv, api } = await startApiServer(hub)
  t.after(() => srv.close())
  const token = hub.users.add('alice', { admin: true })

  await api('instruct', token, {
    requestId: 'plan-art-1',
    text: '/plan @lead @demo artifact consistency check',
  })
  await hub.drain()

  const listedBefore = await api('plans', token, {}, 'GET')
  const planId = listedBefore.data.plans[0].id as number

  await api('plans/execute', token, { planId, mode: 'auto' })
  await hub.drain()

  // While S4 is waiting: artifacts = [计划文档, S3 Architecture Note, S2 PR v2 (merged with S1)] = 3
  const listMid = (await api('plans', token, {}, 'GET')).data.plans[0]
  const detailMid = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(listMid.artifactCount, detailMid.artifactCount)
  assert.equal(detailMid.artifactCount, detailMid.artifacts.length)
  assert.deepEqual(
    (detailMid.artifacts as { title?: string }[]).map((a) => a.title),
    ['计划文档 · Artifact Consistency Plan (v1)', 'S3 Architecture Note', 'S2 PR v2'],
  )
  assert.ok(
    !(detailMid.artifacts as { title?: string }[]).some(
      (a) => a.title === 'Planning Ticket Deliverable',
    ),
  )
  assert.ok(
    !(detailMid.artifacts as { title?: string }[]).some((a) => a.title === 'S4 Waiting Card'),
  )

  // Resume S4 -> ready -> pending_acceptance: artifacts = [结项总结, 计划文档, S4 Final Signoff, S3 Architecture Note, S2 PR v2] = 5
  const s4Step = (detailMid.steps as { stepKey: string; ticketId?: string }[]).find(
    (s) => s.stepKey === 'S4',
  )!
  await api('reply', token, {
    requestId: 'plan-art-2',
    ticketId: s4Step.ticketId,
    text: 'Proceed with S4',
  })
  await hub.drain()

  const listPA = (await api('plans', token, {}, 'GET')).data.plans[0]
  const detailPA = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(detailPA.status, 'pending_acceptance')
  assert.equal(listPA.artifactCount, detailPA.artifactCount)
  assert.equal(detailPA.artifactCount, detailPA.artifacts.length)
  assert.deepEqual(
    (detailPA.artifacts as { title?: string }[]).map((a) => a.title),
    [
      '结项总结 · Artifact Consistency Plan',
      '计划文档 · Artifact Consistency Plan (v1)',
      'S4 Final Signoff',
      'S3 Architecture Note',
      'S2 PR v2',
    ],
  )

  // Accept -> completed: counts remain identical
  await api('plans/accept', token, { planId })
  const listDone = (await api('plans', token, {}, 'GET')).data.plans[0]
  const detailDone = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(detailDone.status, 'completed')
  assert.equal(listDone.artifactCount, detailDone.artifactCount)
  assert.equal(detailDone.artifactCount, detailDone.artifacts.length)
  assert.equal(detailDone.artifacts.length, 5)
})

test('Layer 2: cleanReport validates deliverable.kind, pure handoff is excluded, and handoff + PR surfaces as kind=pr', async (t) => {
  const validDoc = cleanReport({
    status: 'ready',
    deliverable: { kind: 'document', title: 'Doc', body: 'Body' },
  })
  assert.equal(validDoc?.deliverable?.kind, 'document')
  const validHandoff = cleanReport({
    status: 'ready',
    deliverable: { kind: 'handoff', title: 'Handoff', body: 'Notes' },
  })
  assert.equal(validHandoff?.deliverable?.kind, 'handoff')
  const bogusKind = cleanReport({
    status: 'ready',
    deliverable: { kind: 'bogus', title: 'Doc', body: 'Body' },
  })
  assert.equal(bogusKind?.deliverable?.kind, undefined)

  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-l2-handoff-'))
  let now = 1_700_000_000_000
  const main = new ScriptedMainSession()
  main.routeRole = 'lead'
  const agent = new ScriptedAgent((_, n) => [
    { type: 'session', ref: `sess-l2-h-${n}` },
    { type: 'report', status: 'ready', summary: 'done' },
    { type: 'turn_end' },
  ])

  let reqIdx = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run' })
    } else if (card.kind === 'worker_report') {
      reqIdx++
      if (reqIdx === 1) {
        // Pure handoff (no PR) -> excluded
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Step handoff',
          deliverable: { kind: 'handoff', title: 'Internal Ledger', body: 'Internal details' },
        })
      } else {
        // Handoff + PR -> surfaces as kind: 'pr'
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'PR handoff',
          deliverable: { kind: 'handoff', title: 'PR Notes', body: 'Notes' },
          pr: 'https://github.com/acme/app/pull/701',
        })
      }
    }
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-rev': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  hub.receive(cliAsk('l2-h-1', 'internal task'))
  await hub.drain()
  const t1 = hub.tickets()[0]
  assert.deepEqual(hub.deliverables(t1.id), [])

  hub.receive(cliAsk('l2-h-2', 'pr task'))
  await hub.drain()
  const t2 = hub.tickets().find((x) => x.id !== t1.id)!
  const t2Delivs = hub.deliverables(t2.id)
  assert.equal(t2Delivs.length, 1)
  assert.equal(t2Delivs[0].kind, 'pr')
  assert.equal(t2Delivs[0].pr, 'https://github.com/acme/app/pull/701')
  assert.equal(hub.deliverables().length, 1)
})

test('Layer 2: PlanSession child reports default omitted kind to handoff while preserving readReport, downstream context, explicit report/document, and PRs', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-l2-ps-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-deliv-l2-proj-'))
  const projects: ProjectConfig[] = [
    { name: 'demo', kind: 'local', path: projDir, ownerRole: 'lead' },
  ]
  let now = 1_700_000_000_000

  let s2SawS1Context = false
  const childReportsReceived: {
    ticketId: string
    stepKey?: string
    reportId: number
    data: any
  }[] = []
  let planEngineRef!: PlanEngine

  const planSessions = new ScriptedPlanSessions((engine, card) => {
    planEngineRef = engine
    if (card.kind === 'child_report') {
      const rep = engine.readReport(card.planId, card.reportId)
      if (!('error' in rep)) {
        childReportsReceived.push({
          ticketId: card.ticketId,
          stepKey: card.stepKey,
          reportId: card.reportId,
          data: rep.data,
        })
      }
    }
  })

  const agent = new ScriptedAgent((_, n) => [
    { type: 'session', ref: `sess-l2-ps-${n}` },
    { type: 'report', status: 'ready', summary: `worker ${n}` },
    { type: 'turn_end' },
  ])

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Execute step' })
    } else if (card.kind === 'worker_report') {
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      const stepText = ctx.inputs.find((i) => i.source === 'gui')?.text ?? ''
      if (stepText.includes('Step S1:')) {
        // Omitted kind under PlanSession -> defaults to 'handoff'
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S1 complete',
          deliverable: { title: 'S1 Handoff Ledger', body: 'S1_HANDOFF_CONTEXT_BODY' },
        })
      } else if (stepText.includes('Step S2:')) {
        const allInputText = ctx.inputs.map((i) => i.text).join('\n')
        if (
          allInputText.includes('S1 Handoff Ledger') &&
          allInputText.includes('S1_HANDOFF_CONTEXT_BODY')
        ) {
          s2SawS1Context = true
        }
        // Explicit kind: 'report' -> auto-surfaces
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S2 audit complete',
          deliverable: { kind: 'report', title: 'S2 Explicit Audit', body: 'Audit findings' },
        })
      } else if (stepText.includes('Step S3:')) {
        // Omitted kind + PR -> defaults to 'handoff' in report, surfaces as kind: 'pr'
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S3 PR opened',
          deliverable: { title: 'S3 PR Handoff', body: 'Opened PR' },
          pr: 'https://github.com/acme/app/pull/702',
        })
      }
    }
  })

  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    roleSessions,
    planSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-rev': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    projects,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  const { srv, api } = await startApiServer(hub)
  t.after(() => srv.close())
  const token = hub.users.add('alice', { admin: true })

  const created = await api('plans/create', token, {
    title: 'Layer 2 Handoff Default Plan',
    slug: 'l2-handoff-plan',
    summary: 'Verify default handoff behavior',
    project: 'demo',
    bodyMarkdown: '# Design Blueprint',
    steps: [
      { stepKey: 'S1', title: 'Internal Research', role: 'lead' },
      { stepKey: 'S2', title: 'Final Report', role: 'lead', dependsOn: ['S1'] },
      { stepKey: 'S3', title: 'Open PR', role: 'lead', dependsOn: ['S2'] },
    ],
  })
  assert.equal(created.status, 200)
  const planId = created.data.plan.id as number

  await api('plans/execute', token, { planId, mode: 'auto' })
  await hub.drain()

  assert.equal(
    s2SawS1Context,
    true,
    'S2 must still receive S1 handoff context via planContextItemsForTicket fallback',
  )
  const s1Report = childReportsReceived.find((r) => r.stepKey === 'S1')
  assert.ok(s1Report)
  assert.equal(s1Report.data.deliverable.kind, 'handoff')
  assert.equal(s1Report.data.deliverable.body, 'S1_HANDOFF_CONTEXT_BODY')

  const detail = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(detail.status, 'pending_acceptance')
  // Artifacts = [结项总结, 计划文档, S3 PR (#702), S2 Explicit Audit] — S1 handoff is excluded!
  assert.equal(detail.artifactCount, 4)
  assert.equal(detail.artifacts.length, 4)
  assert.deepEqual(
    (detail.artifacts as { title?: string; kind?: string }[]).map((a) => ({
      title: a.title,
      kind: a.kind,
    })),
    [
      { title: '结项总结 · Layer 2 Handoff Default Plan', kind: 'summary' },
      { title: '计划文档 · Layer 2 Handoff Default Plan (v1)', kind: 'plan_doc' },
      { title: 'S3 PR Handoff', kind: 'pr' },
      { title: 'S2 Explicit Audit', kind: 'report' },
    ],
  )
  assert.ok(!String(detail.completionSummary).includes('**S1 Handoff Ledger**'))
  assert.ok(String(detail.completionSummary).includes('**S2 Explicit Audit**'))

  // Global deliverables also excludes S1 handoff and includes S3 PR + S2 Explicit Audit
  const globalDelivs = hub.deliverables()
  assert.deepEqual(
    globalDelivs.map((d) => ({ title: d.title, kind: d.kind })),
    [
      { title: 'S3 PR Handoff', kind: 'pr' },
      { title: 'S2 Explicit Audit', kind: 'report' },
    ],
  )
  assert.ok(planEngineRef)
})

test('Layer 2: PlanSession publish_artifact & remove_artifact curate reports, files, and PRs with validation and cascade delete', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-l2-curate-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-deliv-l2-cproj-'))
  const outsideDir = mkdtempSync(join(tmpdir(), 'sa-deliv-l2-outside-'))
  mkdirSync(join(projDir, 'docs'), { recursive: true })
  const diagPath = join(projDir, 'docs', 'diag.md')
  writeFileSync(diagPath, '# Diagnostics\nAll systems go.\n', 'utf8')
  const outsidePath = join(outsideDir, 'secret.txt')
  writeFileSync(outsidePath, 'SECRET', 'utf8')
  symlinkSync(outsidePath, join(projDir, 'docs', 'escape-link.txt'))

  const projects: ProjectConfig[] = [
    { name: 'demo', kind: 'local', path: projDir, ownerRole: 'lead' },
  ]
  let now = 1_700_000_000_000

  let capturedEngine!: PlanEngine
  const childReportIds: Record<string, number> = {}
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    capturedEngine = engine
    if (card.kind === 'child_report' && card.stepKey) {
      childReportIds[card.stepKey] = card.reportId
    }
  })

  const agent = new ScriptedAgent((_, n) => [
    { type: 'session', ref: `sess-l2-c-${n}` },
    { type: 'report', status: 'ready', summary: `worker ${n}` },
    { type: 'turn_end' },
  ])

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step' })
    } else if (card.kind === 'worker_report') {
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      const stepText = ctx.inputs.find((i) => i.source === 'gui')?.text ?? ''
      if (stepText.includes('Step S1:')) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S1 handoff ready',
          deliverable: {
            title: 'S1 Design Handoff',
            body: 'SECRET_BODY_SHOULD_NOT_JOURNAL',
            links: ['https://example.com/s1'],
          },
        })
      } else if (stepText.includes('Step S2:')) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S2 PR ready',
          deliverable: {
            title: 'S2 Raw PR Title',
            body: 'PR body',
            links: ['https://example.com/pr-raw'],
          },
          pr: 'https://github.com/acme/app/pull/808',
        })
      } else {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Other ticket done',
          deliverable: { title: 'Other Ticket Doc', body: 'Outside plan' },
        })
      }
    }
  })

  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    roleSessions,
    planSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-rev': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    projects,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  const { srv, api } = await startApiServer(hub)
  t.after(() => srv.close())
  const token = hub.users.add('alice', { admin: true })

  // Create an unrelated ticket outside the plan to test cross-plan reportId rejection
  await api('ask', token, { requestId: 'l2-outside-t', text: 'standalone work' })
  await hub.drain()
  const outsideTicket = hub.tickets().find((x) => x.planId === undefined)!

  const created = await api('plans/create', token, {
    title: 'Curated Plan',
    slug: 'curated-plan',
    summary: 'Test curation',
    project: 'demo',
    bodyMarkdown: '# Blueprint',
    steps: [
      { stepKey: 'S1', title: 'Draft notes', role: 'lead' },
      { stepKey: 'S2', title: 'Open PR', role: 'lead', dependsOn: ['S1'] },
    ],
  })
  const planId = created.data.plan.id as number
  await api('plans/execute', token, { planId, mode: 'auto' })
  await hub.drain()

  // Insert an untyped legacy report on an ad-hoc ticket bound to this plan to verify curatedHidesUntyped
  const rawDbSetup = new DatabaseSync(dbPath)
  const outsideReportRow = rawDbSetup
    .prepare('SELECT id FROM report WHERE ticket_id = ? ORDER BY id DESC LIMIT 1')
    .get(outsideTicket.id) as { id: number }
  const s1StepTicketId = (await api('plans/detail', token, { planId }, 'GET')).data.plan.steps[0]
    .ticketId as string
  const s2StepTicketId = (await api('plans/detail', token, { planId }, 'GET')).data.plan.steps[1]
    .ticketId as string
  rawDbSetup
    .prepare(
      'INSERT INTO ticket (id, short_name, mandate, channel, placement, plan_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    )
    .run('T-adhoc-legacy', 'adhoc-legacy', '{}', '{"source":"gui"}', '{"role":"lead"}', planId, now)
  rawDbSetup
    .prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, created_at) VALUES (?, ?, 'ended', 'work', 'p', ?)",
    )
    .run('A-adhoc-legacy', 'T-adhoc-legacy', now)
  rawDbSetup
    .prepare(
      "INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, 'ready', ?, ?, 'role')",
    )
    .run(
      'T-adhoc-legacy',
      'A-adhoc-legacy',
      JSON.stringify({
        status: 'ready',
        deliverable: { title: 'Untyped Legacy Adhoc', body: 'legacy noise' },
      }),
      now,
    )
  rawDbSetup.close()

  // Before curation: Plan shows summary + plan_doc + S2 PR + Untyped Legacy Adhoc (S1 handoff hidden)
  const beforeCurate = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(beforeCurate.artifacts.length, 4)

  // 1. Promote S1 handoff reportId -> surfaces as curated document
  const promS1 = await capturedEngine.publishArtifact(planId, {
    reportId: childReportIds.S1,
    kind: 'document',
    title: 'Promoted S1 Design',
  })
  assert.equal(promS1.ok, true)

  // 2. Promote S2 PR reportId with curated title & extra link -> deduplicates against raw S2 PR and unions links
  const promS2 = await capturedEngine.publishArtifact(planId, {
    reportId: childReportIds.S2,
    kind: 'pr',
    title: 'Curated PR #808',
    links: ['https://example.com/pr-curated'],
  })
  assert.equal(promS2.ok, true)

  // 3. Upsert custom key twice -> updates in place without duplicate rows
  const custom1 = await capturedEngine.publishArtifact(planId, {
    key: 'custom-doc',
    kind: 'document',
    title: 'Custom Doc v1',
    body: 'First body',
  })
  assert.equal(custom1.ok, true)
  const custom2 = await capturedEngine.publishArtifact(planId, {
    key: 'custom-doc',
    kind: 'document',
    title: 'Custom Doc v2',
    body: 'Updated body',
  })
  assert.equal(custom2.ok, true)

  // 4. Publish valid workspace filePath -> succeeds with kind='file' & resolved path
  const fileRes = await capturedEngine.publishArtifact(planId, {
    filePath: 'docs/diag.md',
    title: 'Diagnostic Report',
  })
  assert.equal(fileRes.ok, true)
  if (fileRes.ok) {
    assert.equal(fileRes.artifact.kind, 'file')
    assert.equal(fileRes.artifact.filePath, realpathSync(diagPath))
  }

  // 5. Reject path traversal, symlink escape, missing file, directory, invalid kind, cross-plan reportId
  assert.equal(
    (await capturedEngine.publishArtifact(planId, { filePath: '../outside.txt', title: 'Bad' })).ok,
    false,
  )
  assert.equal(
    (
      await capturedEngine.publishArtifact(planId, {
        filePath: 'docs/escape-link.txt',
        title: 'Symlink',
      })
    ).ok,
    false,
  )
  assert.equal(
    (
      await capturedEngine.publishArtifact(planId, {
        filePath: 'docs/missing.md',
        title: 'Missing',
      })
    ).ok,
    false,
  )
  assert.equal(
    (await capturedEngine.publishArtifact(planId, { filePath: 'docs', title: 'Dir' })).ok,
    false,
  )
  assert.equal(
    (
      await capturedEngine.publishArtifact(planId, {
        kind: 'bogus' as any,
        title: 'Bad',
        body: 'x',
      })
    ).ok,
    false,
  )
  assert.equal(
    (await capturedEngine.publishArtifact(planId, { reportId: outsideReportRow.id })).ok,
    false,
  )

  // Verify Plan artifacts & global deliverables after curation:
  // - Untyped Legacy Adhoc is suppressed because curated artifacts exist!
  // - S2 PR deduplicated (only Curated PR #808 with unioned links)
  // - custom-doc appears once with Custom Doc v2
  const listedCurated = (await api('plans', token, {}, 'GET')).data.plans[0]
  const detailCurated = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(listedCurated.artifactCount, detailCurated.artifactCount)
  assert.equal(detailCurated.artifactCount, detailCurated.artifacts.length)
  assert.equal(detailCurated.artifacts.length, 6) // summary + plan_doc + 4 curated artifacts
  const curatedPr = (detailCurated.artifacts as any[]).find((a) => a.title === 'Curated PR #808')
  assert.ok(curatedPr)
  assert.equal(curatedPr.curated, true)
  assert.deepEqual(curatedPr.links.sort(), [
    'https://example.com/pr-curated',
    'https://example.com/pr-raw',
  ])
  assert.ok(!(detailCurated.artifacts as any[]).some((a) => a.title === 'S2 Raw PR Title'))
  assert.ok(!(detailCurated.artifacts as any[]).some((a) => a.title === 'Untyped Legacy Adhoc'))
  assert.ok(!(detailCurated.artifacts as any[]).some((a) => a.title === 'Custom Doc v1'))
  assert.ok((detailCurated.artifacts as any[]).some((a) => a.title === 'Custom Doc v2'))
  assert.ok(
    (detailCurated.artifacts as any[]).some(
      (a) => a.title === 'Diagnostic Report' && a.filePath === realpathSync(diagPath),
    ),
  )

  // Global deliverables includes curated items + standalone outsideTicket, with S2 PR deduplicated
  const globalDelivs = hub.deliverables()
  assert.equal(globalDelivs.filter((d) => d.pr?.includes('808')).length, 1)
  assert.ok(globalDelivs.some((d) => d.title === 'Promoted S1 Design' && d.curated === true))
  assert.ok(globalDelivs.some((d) => d.title === 'Diagnostic Report' && d.kind === 'file'))
  assert.ok(
    globalDelivs.some((d) => d.title === 'Other Ticket Doc' && d.ticketId === outsideTicket.id),
  )

  // Journal must not leak untrusted deliverable body text (standing rule #14)
  const rawDbCheck = new DatabaseSync(dbPath, { readOnly: true })
  const pubJournals = rawDbCheck
    .prepare("SELECT data FROM journal WHERE kind = 'plan.artifact_published'")
    .all() as { data: string }[]
  assert.equal(pubJournals.length, 5)
  for (const j of pubJournals) {
    assert.equal(j.data.includes('SECRET_BODY_SHOULD_NOT_JOURNAL'), false)
    assert.equal(j.data.includes('Promoted S1 Design'), false)
  }
  rawDbCheck.close()

  // 6. remove_artifact removes custom-doc and keeps counts consistent
  const rem = capturedEngine.removeArtifact(planId, { key: 'custom-doc' })
  assert.equal(rem.ok, true)
  assert.equal(capturedEngine.removeArtifact(planId, { key: 'custom-doc' }).ok, false)

  const listedAfterRem = (await api('plans', token, {}, 'GET')).data.plans[0]
  const detailAfterRem = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(listedAfterRem.artifactCount, detailAfterRem.artifactCount)
  assert.equal(detailAfterRem.artifactCount, detailAfterRem.artifacts.length)
  assert.equal(detailAfterRem.artifacts.length, 5)
  assert.ok(!(detailAfterRem.artifacts as any[]).some((a) => a.title === 'Custom Doc v2'))
  assert.ok(s1StepTicketId && s2StepTicketId)

  // 7. deletePlan cascades deletion of plan_artifact rows
  await api('plans/cancel', token, { planId })
  const delRes = await api('plans/delete', token, { planId })
  assert.equal(delRes.status, 200)
  const rawDbAfterDel = new DatabaseSync(dbPath, { readOnly: true })
  const remainingCount = (
    rawDbAfterDel
      .prepare('SELECT COUNT(*) AS n FROM plan_artifact WHERE plan_id = ?')
      .get(planId) as { n: number }
  ).n
  rawDbAfterDel.close()
  assert.equal(remainingCount, 0)
})

test('Layer 2: prompts document handoff vs artifact semantics while preserving rolePromptSections stable prefix', () => {
  const role = ROLES[0]
  const workA = rolePromptSections(role, {
    mode: 'work',
    stepsSummary: 'Phase: working',
    decisionsSummary: '- [decided] a: b',
  })
  const workB = rolePromptSections(role, {
    mode: 'work',
    stepsSummary: 'Phase: ended',
    decisionsSummary: '- [decided] a: c',
  })
  assert.deepEqual(
    workA.stable.map((s) => s.text),
    workB.stable.map((s) => s.text),
    'rolePromptSections stable sections must stay invariant across dynamic adaptive state',
  )
  const workBase = workA.stable.find((s) => s.id === 'base')!.text
  const planBase = rolePromptSections(role, { mode: 'plan' }).stable.find(
    (s) => s.id === 'base',
  )!.text
  assert.match(workBase, /kind: "handoff"/)
  assert.match(planBase, /kind: "handoff"/)

  const ps = planPromptSections({ planId: 7, role, isReadOnly: false })
  const psBase = ps.stable.find((s) => s.id === 'base')!.text
  const psPlatform = ps.stable.find((s) => s.id === 'platform')!.text
  assert.match(psBase, /publish_artifact/)
  assert.match(psBase, /handoff/)
  assert.match(psPlatform, /publish_artifact, remove_artifact/)

  assert.match(REPORT_INSTRUCTIONS, /"handoff"/)
  assert.match(REPORT_INSTRUCTIONS, /"document" \| "report" \| "handoff"/)
})

test('Layer 3: verified workspace report.files, PlanDetailView.stepReports deduplication, unchanged artifactCount, and planContext omission', async (t) => {
  // Untrusted files array in raw agent report JSON must never be trusted directly
  const cleanedUntrusted = cleanReport({
    status: 'ready',
    summary: 'x',
    files: ['/etc/passwd'],
  })
  assert.equal(cleanedUntrusted?.files, undefined)

  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-l3-work-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-deliv-l3-proj-'))
  const outsideDir = mkdtempSync(join(tmpdir(), 'sa-deliv-l3-outside-'))
  mkdirSync(join(projDir, 'docs'), { recursive: true })
  const verifiedPath = join(projDir, 'docs', 'verified-report.md')
  writeFileSync(verifiedPath, '# Verified Report\nWorkspace content.\n', 'utf8')
  const outsidePath = join(outsideDir, 'outside-secret.txt')
  writeFileSync(outsidePath, 'OUTSIDE_SECRET', 'utf8')
  symlinkSync(outsidePath, join(projDir, 'docs', 'escape.txt'))

  const projects: ProjectConfig[] = [
    { name: 'demo', kind: 'local', path: projDir, ownerRole: 'lead' },
  ]
  let now = 1_700_000_000_000

  let capturedEngine!: PlanEngine
  const childReportIds: Record<string, number> = {}
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    capturedEngine = engine
    if (card.kind === 'child_report' && card.stepKey) {
      childReportIds[card.stepKey] = card.reportId
    }
  })

  const agent = new ScriptedAgent((_, n) => [
    { type: 'session', ref: `sess-l3-${n}` },
    { type: 'report', status: 'ready', summary: `worker ${n}` },
    { type: 'turn_end' },
  ])

  let s2Resumed = false
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step' })
    } else if (card.kind === 'followup') {
      s2Resumed = true
      engine.spawn(card.ticketId, card.role, { prompt: 'Resume S2' })
    } else if (card.kind === 'worker_report') {
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      const stepText = ctx.inputs.find((i) => i.source === 'gui')?.text ?? ''
      if (stepText.includes('Step S1:')) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S1 doc ready',
          deliverable: {
            kind: 'document',
            title: 'S1 Verified Doc',
            body: 'See docs/verified-report.md, docs/missing.md, and docs/escape.txt',
          },
        })
      } else if (stepText.includes('Step S2:')) {
        if (!s2Resumed) {
          await engine.report(card.ticketId, card.role, {
            status: 'waiting',
            summary: 'Need approval on intermediate step',
          })
        } else {
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            summary: 'S2 handoff ready',
            deliverable: {
              kind: 'handoff',
              title: 'S2 Internal Handoff',
              body: 'Handing off docs/verified-report.md to PlanSession',
            },
          })
        }
      } else if (stepText.includes('Step S3:')) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'S3 PR ready',
          deliverable: {
            kind: 'handoff',
            title: 'S3 Handoff With PR',
            body: 'PR opened',
          },
          pr: 'https://github.com/acme/repo/pull/303',
        })
      }
    }
  })

  const main = new ScriptedMainSession()
  main.routeRole = 'lead'

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: main,
    roleSessions,
    planSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-rev': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    projects,
    now: () => (now += 1000),
  })
  t.after(() => hub.close())

  const { srv, api } = await startApiServer(hub)
  t.after(() => srv.close())
  const token = hub.users.add('alice', { admin: true })

  const created = await api('plans/create', token, {
    title: 'Layered Artifacts Plan',
    slug: 'layered-artifacts',
    summary: 'Layer 3 test',
    project: 'demo',
    bodyMarkdown: '# Design',
    steps: [
      { stepKey: 'S1', title: 'Verified Doc', role: 'lead' },
      { stepKey: 'S2', title: 'Handoff Step', role: 'lead', dependsOn: ['S1'] },
      { stepKey: 'S3', title: 'PR Step', role: 'lead', dependsOn: ['S2'] },
    ],
  })
  const planId = created.data.plan.id as number

  await api('plans/execute', token, { planId, mode: 'auto' })
  await hub.drain()

  const detailMid = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  const s2Step = (detailMid.steps as { stepKey: string; ticketId?: string }[]).find(
    (s) => s.stepKey === 'S2',
  )!
  await api('reply', token, {
    requestId: 'l3-s2-reply',
    ticketId: s2Step.ticketId,
    text: 'Proceed S2',
  })
  await hub.drain()

  const listed = (await api('plans', token, {}, 'GET')).data.plans[0]
  const detail = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(detail.status, 'pending_acceptance')
  assert.equal(listed.artifactCount, detail.artifactCount)
  assert.equal(detail.artifactCount, detail.artifacts.length)
  assert.equal(detail.artifacts.length, 4)

  const artifacts = detail.artifacts as {
    title?: string
    kind?: string
    files?: string[]
    pr?: string
  }[]
  assert.deepEqual(
    artifacts.map((a) => a.title),
    [
      '结项总结 · Layered Artifacts Plan',
      '计划文档 · Layered Artifacts Plan (v1)',
      'S3 Handoff With PR',
      'S1 Verified Doc',
    ],
  )
  const s1Art = artifacts.find((a) => a.title === 'S1 Verified Doc')!
  assert.equal(s1Art.kind, 'document')
  assert.deepEqual(s1Art.files, [verifiedPath])
  const s3Art = artifacts.find((a) => a.title === 'S3 Handoff With PR')!
  assert.equal(s3Art.kind, 'pr')

  const globalDelivs = hub.deliverables()
  const s1Global = globalDelivs.find((d) => d.title === 'S1 Verified Doc')!
  assert.deepEqual(s1Global.files, [verifiedPath])

  // stepReports includes S2 pure handoff + earlier waiting report, excludes S1 & S3 artifacts
  const stepReports = detail.stepReports as {
    reportId: number
    title?: string
    body?: string
    status: string
    kind?: string
    files?: string[]
    pr?: string
  }[]
  assert.equal(stepReports.length, 2)
  const s2Handoff = stepReports.find((r) => r.title === 'S2 Internal Handoff')!
  assert.equal(s2Handoff.kind, 'handoff')
  assert.equal(s2Handoff.status, 'ready')
  assert.deepEqual(s2Handoff.files, [verifiedPath])
  const s2Waiting = stepReports.find((r) => r.status === 'waiting')!
  assert.equal(s2Waiting.body, 'Need approval on intermediate step')
  assert.ok(!stepReports.some((r) => r.title === 'S1 Verified Doc'))
  assert.ok(
    !stepReports.some((r) => r.title === 'S3 Handoff With PR' || r.pr?.includes('/pull/303')),
  )

  // Curating S2 handoff promotes it to artifacts and excludes its sourceReportId from stepReports
  const s2HandoffReportId = childReportIds.S2
  assert.ok(typeof s2HandoffReportId === 'number')
  const prom = await capturedEngine.publishArtifact(planId, {
    reportId: s2HandoffReportId,
    kind: 'document',
    key: 'promoted-s2',
    title: 'Promoted S2',
  })
  assert.equal(prom.ok, true)

  const listedCurated = (await api('plans', token, {}, 'GET')).data.plans[0]
  const detailCurated = (await api('plans/detail', token, { planId }, 'GET')).data.plan
  assert.equal(listedCurated.artifactCount, detailCurated.artifactCount)
  assert.equal(detailCurated.artifactCount, detailCurated.artifacts.length)
  assert.equal(detailCurated.artifacts.length, 5)
  assert.ok(
    (detailCurated.artifacts as { title?: string }[]).some((a) => a.title === 'Promoted S2'),
  )
  const curatedStepReports = detailCurated.stepReports as { reportId: number; title?: string }[]
  assert.equal(curatedStepReports.length, 1)
  assert.ok(
    !curatedStepReports.some(
      (r) => r.reportId === s2HandoffReportId || r.title === 'S2 Internal Handoff',
    ),
  )

  // planContext must omit artifacts & stepReports (Standing Rule #73)
  const pCtx = capturedEngine.planContext(planId)
  assert.ok(!('error' in pCtx))
  assert.equal('artifacts' in pCtx.plan, false)
  assert.equal('stepReports' in pCtx.plan, false)

  // Summary mode (includeBody: false) omits body while setting hasBody, and reportId fetches full body.
  const summaryRes = await api('deliverables', token, { limit: 10, includeBody: false }, 'POST')
  assert.equal(summaryRes.status, 200)
  const summaryItems = summaryRes.data.deliverables as {
    reportId: number
    body?: string
    hasBody?: boolean
  }[]
  assert.ok(summaryItems.length > 0)
  for (const item of summaryItems) {
    assert.equal('body' in item, false)
    assert.equal(typeof item.hasBody, 'boolean')
  }
  const withBodyItem = summaryItems.find((item) => item.hasBody === true)
  assert.ok(withBodyItem)
  const detailRes = await api(
    'deliverables',
    token,
    { reportId: withBodyItem.reportId, includeBody: true, limit: 1 },
    'POST',
  )
  assert.equal(detailRes.status, 200)
  const detailItems = detailRes.data.deliverables as {
    reportId: number
    body?: string
    hasBody?: boolean
  }[]
  assert.equal(detailItems.length, 1)
  assert.equal(detailItems[0].reportId, withBodyItem.reportId)
  assert.ok(typeof detailItems[0].body === 'string' && detailItems[0].body.length > 0)
  assert.equal(detailItems[0].hasBody, true)
})

test('SQLite pre-filter with candidate hydration matches unfiltered-then-filtered parity across query, kind, includeBody: false, superseding, PR inheritance, cross-ticket PR merge, hub_state titles, project names, and curated artifacts', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  let now = 1_760_000_000_000
  const projects: ProjectConfig[] = [
    { id: 'proj-apollo', name: 'Apollo Frontend', kind: 'local', path: '/tmp/apollo' },
    { id: 'proj-zeus', name: 'Zeus Backend', kind: 'local', path: '/tmp/zeus' },
  ]

  const addTicket = (
    id: string,
    shortName: string,
    placement: Record<string, unknown>,
    opts?: { longLived?: boolean; planId?: number; ticketTitle?: string },
  ) => {
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, plan_id, created_at)
       VALUES (?, ?, '{}', '[]', ?, ?, ?, ?)`,
    ).run(
      id,
      shortName,
      JSON.stringify(opts?.longLived ? { longLived: true } : {}),
      JSON.stringify(placement),
      opts?.planId ?? null,
      (now += 10),
    )
    if (opts?.ticketTitle) {
      setState(db, `ticket_title:${id}`, opts.ticketTitle)
    }
  }

  const addAssign = (id: string, ticketId: string, role = 'work') => {
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES (?, ?, ?, 'done', '', ?)`,
    ).run(id, ticketId, role, (now += 10))
  }

  // 1. Non-long-lived ticket where newer report supersedes older matching report.
  addTicket('T-SUPER', 't-super', { initiator: 'alice', role: 'coder', projectId: 'proj-zeus' })
  addAssign('A-SUPER-1', 'T-SUPER', 'coder')
  addAssign('A-SUPER-2', 'T-SUPER', 'coder')
  insertReport(db, {
    ticketId: 'T-SUPER',
    assignmentId: 'A-SUPER-1',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'old',
      deliverable: {
        kind: 'report',
        title: 'Superseded Legacy Needle',
        body: 'old-superseded-token',
      },
    },
    at: (now += 100),
  })
  insertReport(db, {
    ticketId: 'T-SUPER',
    assignmentId: 'A-SUPER-2',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'new',
      deliverable: { kind: 'document', title: 'Current Final Doc', body: 'fresh-final-body' },
    },
    at: (now += 100),
  })

  // 2. Non-long-lived ticket where newer report inherits PR from earlier report (kind becomes 'pr').
  addTicket('T-INHERIT', 't-inherit', { initiator: 'alice', role: 'coder' })
  addAssign('A-INH-1', 'T-INHERIT', 'coder')
  addAssign('A-INH-2', 'T-INHERIT', 'coder')
  insertReport(db, {
    ticketId: 'T-INHERIT',
    assignmentId: 'A-INH-1',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'opened pr',
      pr: 'https://github.com/org/repo/pull/501',
    },
    at: (now += 100),
  })
  insertReport(db, {
    ticketId: 'T-INHERIT',
    assignmentId: 'A-INH-2',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'finalized',
      deliverable: { title: 'Inherited PR Final Summary', body: 'all review checks passed' },
    },
    at: (now += 100),
  })

  // 3. Cross-ticket PR merge: older sibling carries unique file/link, newer sibling carries title.
  const sharedPr = 'https://github.com/org/repo/pull/502'
  addTicket('T-PR-OLD', 't-pr-old', { initiator: 'alice', role: 'coder', projectId: 'proj-zeus' })
  addAssign('A-PR-OLD', 'T-PR-OLD', 'coder')
  insertReport(db, {
    ticketId: 'T-PR-OLD',
    assignmentId: 'A-PR-OLD',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'old sibling',
      pr: sharedPr,
      files: ['src/sibling-only-502.ts'],
      deliverable: { links: ['https://example.com/sibling-502'] },
    },
    at: (now += 100),
  })
  addTicket('T-PR-NEW', 't-pr-new', { initiator: 'alice', role: 'coder', projectId: 'proj-apollo' })
  addAssign('A-PR-NEW', 'T-PR-NEW', 'coder')
  insertReport(db, {
    ticketId: 'T-PR-NEW',
    assignmentId: 'A-PR-NEW',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'new sibling',
      pr: `${sharedPr}/files`,
      deliverable: { title: 'Merged PR 502 Headline', body: 'merged pr headline body' },
    },
    at: (now += 100),
  })

  // 4. hub_state ticket_title + c.projects display name + JSON-escaped chars + Unicode case folding.
  addTicket(
    'T-META',
    't-meta',
    { initiator: 'alice', role: 'planner', projectId: 'proj-apollo' },
    { ticketTitle: 'Quarterly Security Audit' },
  )
  addAssign('A-META', 'T-META', 'planner')
  insertReport(db, {
    ticketId: 'T-META',
    assignmentId: 'A-META',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'ok',
      deliverable: {
        kind: 'document',
        title: 'Über Architecture Spec',
        body: 'Inspect path "C:\\Users\\Alice\\spec.md" carefully.',
      },
    },
    at: (now += 100),
  })

  // 5. File-only and link-only deliverables.
  addTicket('T-FILE', 't-file', { initiator: 'alice', role: 'coder' })
  addAssign('A-FILE', 'T-FILE', 'coder')
  insertReport(db, {
    ticketId: 'T-FILE',
    assignmentId: 'A-FILE',
    origin: 'role',
    status: 'ready',
    data: { status: 'ready', summary: 'files', files: ['docs/artifact-only.md'] },
    at: (now += 100),
  })

  addTicket('T-LINK', 't-link', { initiator: 'alice', role: 'coder' })
  addAssign('A-LINK', 'T-LINK', 'coder')
  insertReport(db, {
    ticketId: 'T-LINK',
    assignmentId: 'A-LINK',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'links',
      deliverable: { links: ['https://example.com/only-link'] },
    },
    at: (now += 100),
  })

  addTicket('T-DIFF', 't-diff', { initiator: 'alice', role: 'coder' })
  addAssign('A-DIFF', 'T-DIFF', 'coder')
  insertReport(db, {
    ticketId: 'T-DIFF',
    assignmentId: 'A-DIFF',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'diff ready',
      diffTargets: [{ repoPath: '/tmp/repo-a', sourceRef: 'feat/diff', targetRef: 'master' }],
      deliverable: { kind: 'handoff', title: 'Branch Diff Review', body: 'Inspect branch diff' },
    },
    at: (now += 100),
  })

  // 6. Long-lived ticket with two distinct bodies and empty titles (tests includeBody: false dedup).
  addTicket('T-LL-BODY', 't-ll-body', { initiator: 'alice', role: 'coder' }, { longLived: true })
  addAssign('A-LL-1', 'T-LL-BODY', 'coder')
  addAssign('A-LL-2', 'T-LL-BODY', 'coder')
  insertReport(db, {
    ticketId: 'T-LL-BODY',
    assignmentId: 'A-LL-1',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'ok',
      deliverable: { kind: 'report', body: 'Distinct long-lived body one' },
    },
    at: (now += 100),
  })
  insertReport(db, {
    ticketId: 'T-LL-BODY',
    assignmentId: 'A-LL-2',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'ok',
      deliverable: { kind: 'report', body: 'Distinct long-lived body two' },
    },
    at: (now += 100),
  })

  // 7. Curated plan artifact enriched by a ticket report.
  const planId = insertPlan(db, {
    sessionId: 'PS-APOLLO',
    slug: 'apollo-rollout',
    title: 'Apollo Rollout Plan',
    summary: 'rollout',
    bodyMarkdown: '# Rollout',
    status: 2,
    projectId: null,
    projectName: null,
    authorRole: 'planner',
    orchestratorRoleId: null,
    orchestratorRole: 'planner',
    planningTicketId: null,
    initiator: 'alice',
    syncToProjectFile: false,
    createdAt: (now += 10),
    updatedAt: now,
  })
  addTicket(
    'T-CUR-SRC',
    't-cur-src',
    { initiator: 'alice', role: 'planner', projectId: 'proj-apollo' },
    { planId },
  )
  addAssign('A-CUR-SRC', 'T-CUR-SRC', 'planner')
  const curSrcReportId = insertReport(db, {
    ticketId: 'T-CUR-SRC',
    assignmentId: 'A-CUR-SRC',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'curated source',
      files: ['reports/curated-enrichment.csv'],
      deliverable: {
        kind: 'report',
        title: 'Raw Source Report',
        body: 'raw body',
        links: ['https://example.com/curated-enrichment'],
      },
    },
    at: (now += 100),
  })
  upsertPlanArtifact(db, {
    planId,
    key: 'exec-summary',
    kind: 'document',
    title: 'Executive Rollout Summary',
    body: 'Curated summary for stakeholders',
    sourceTicketId: 'T-CUR-SRC',
    sourceReportId: curSrcReportId,
    role: 'planner',
    at: (now += 100),
  })

  const ctx = { db, now: () => now + 1000, projects }
  const allFull = deliverables(ctx)

  const unfilteredThenFiltered = (f: DeliverableFilter): DeliverableView[] => {
    const kinds =
      f.kind !== undefined ? new Set(Array.isArray(f.kind) ? f.kind : [f.kind]) : undefined
    const query = f.query?.trim().toLowerCase()
    const filtered = allFull
      .filter((d) => {
        if (d.kind === 'handoff') return false
        if (kinds && kinds.size > 0 && (!d.kind || !kinds.has(d.kind))) return false
        if (typeof f.planId === 'number' && d.planId !== f.planId) return false
        if (typeof f.curated === 'boolean' && Boolean(d.curated) !== f.curated) return false
        if (query) {
          const fields = [
            d.title,
            d.body,
            d.ticketTitle,
            d.ticketId,
            d.project,
            d.role,
            d.planTitle,
            d.planSlug,
            d.kind,
            d.pr,
            d.filePath,
            ...(d.files ?? []),
            ...d.links,
          ]
          if (!fields.some((val) => val !== undefined && val.toLowerCase().includes(query))) {
            return false
          }
        }
        return true
      })
      .map((d) => {
        if (f.includeBody !== false) return d
        const { body: _omitted, ...rest } = d
        return { ...rest, hasBody: Boolean(d.hasBody || d.body?.trim()) }
      })
    return typeof f.limit === 'number' ? filtered.slice(0, f.limit) : filtered
  }

  const cases: DeliverableFilter[] = [
    { query: 'Superseded Legacy Needle' },
    { query: 'Superseded Legacy Needle', limit: 10 },
    { query: 'old-superseded-token', limit: 10 },
    { query: 'pull/501' },
    { query: 'pull/501', limit: 10 },
    { kind: 'pr' },
    { kind: 'pr', limit: 10 },
    { kind: 'pr', includeBody: false, limit: 10 },
    { query: 'sibling-only-502.ts' },
    { query: 'sibling-only-502.ts', limit: 10 },
    { query: 'quarterly security' },
    { query: 'quarterly security', limit: 10 },
    { query: 'apollo frontend' },
    { query: 'apollo frontend', limit: 10 },
    { query: '"C:\\Users\\Alice' },
    { query: '"C:\\Users\\Alice', limit: 10 },
    { query: 'über' },
    { query: 'über', limit: 10 },
    { kind: 'document', includeBody: false },
    { kind: 'document', includeBody: false, limit: 10 },
    { kind: 'report', includeBody: false },
    { kind: 'report', includeBody: false, limit: 10 },
    { kind: 'file', includeBody: false },
    { kind: 'link', includeBody: false },
    { kind: 'diff', includeBody: false },
    { kind: 'diff', includeBody: false, limit: 10 },
    { kind: ['file', 'link'], limit: 10 },
    { kind: ['diff', 'link'], limit: 10 },
    { kind: 'summary' },
    { kind: 'summary', limit: 10 },
    { query: 'Executive Rollout Summary' },
    { query: 'Executive Rollout Summary', limit: 10 },
    { query: 'curated-enrichment.csv', limit: 10 },
    { curated: false, kind: 'pr', limit: 10 },
    { curated: false, query: 'apollo frontend', limit: 10 },
    { includeBody: false },
    { includeBody: false, limit: 10 },
  ]

  for (const fc of cases) {
    assert.deepEqual(
      deliverables(ctx, fc),
      unfilteredThenFiltered(fc),
      `SQLite pre-filter parity mismatch for ${JSON.stringify(fc)}`,
    )
  }

  // Spot-check key invariants explicitly.
  assert.deepEqual(deliverables(ctx, { query: 'Superseded Legacy Needle', limit: 10 }), [])
  const inheritedPr = deliverables(ctx, { kind: 'pr', limit: 10 }).find(
    (d) => d.ticketId === 'T-INHERIT',
  )
  assert.ok(inheritedPr)
  assert.equal(inheritedPr.pr, 'https://github.com/org/repo/pull/501')
  assert.equal(inheritedPr.title, 'Inherited PR Final Summary')

  const curatedSummary = deliverables(ctx, { query: 'Executive Rollout Summary', limit: 10 })
  assert.equal(curatedSummary.length, 1)
  assert.deepEqual(curatedSummary[0].files, ['reports/curated-enrichment.csv'])
  assert.equal(curatedSummary[0].project, 'Apollo Frontend')

  const diffItems = deliverables(ctx, { kind: 'diff', includeBody: false, limit: 10 })
  assert.equal(diffItems.length, 1)
  assert.equal(diffItems[0].ticketId, 'T-DIFF')
  assert.equal(diffItems[0].kind, 'diff')
  assert.equal(diffItems[0].hasBody, true)
  assert.equal(diffItems[0].body, undefined)
})

test('Non-matching query over multi-hundred-report DB returns zero rows from listDeliverableReportRows and skips hub_state ticket_title lookups and JSON.parse', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  const now = 1_760_100_000_000
  const reportCount = 300
  db.exec('BEGIN')
  const insTicket = db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
     VALUES (?, ?, '{}', '[]', '{}', ?, ?)`,
  )
  const insAssign = db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES (?, ?, 'work', 'done', '', ?)`,
  )
  for (let i = 0; i < reportCount; i++) {
    const tid = `T-BULK-${i}`
    const aid = `A-BULK-${i}`
    insTicket.run(
      tid,
      `bulk-${i}`,
      JSON.stringify({ role: 'coder', project: 'proj-bulk' }),
      now + i,
    )
    insAssign.run(aid, tid, now + i)
    setState(db, `ticket_title:${tid}`, `Bulk Ticket Title ${i}`)
    insertReport(db, {
      ticketId: tid,
      assignmentId: aid,
      origin: 'role',
      status: 'ready',
      data: {
        status: 'ready',
        summary: `done ${i}`,
        deliverable: {
          kind: i % 2 === 0 ? 'document' : 'report',
          title: `Bulk Deliverable ${i}`,
          body: `Detailed report body content for item ${i}`,
        },
      },
      at: now + i * 10,
    })
  }
  db.exec('COMMIT')

  const missingQuery = 'no-such-deliverable-match-xyz'
  assert.deepEqual(listDeliverableReportRows(db, { query: missingQuery }), [])

  let hubStateTitleLookups = 0
  const origPrepare = db.prepare.bind(db)
  db.prepare = ((sql: string) => {
    if (sql.includes('FROM hub_state WHERE key IN')) {
      hubStateTitleLookups++
    }
    return origPrepare(sql)
  }) as typeof db.prepare

  let jsonParseCalls = 0
  const origJsonParse = JSON.parse
  JSON.parse = ((...args: Parameters<typeof JSON.parse>) => {
    jsonParseCalls++
    return origJsonParse(...args)
  }) as typeof JSON.parse

  try {
    const ctx = { db, now: () => now + 100_000 }
    assert.deepEqual(deliverables(ctx, { limit: 20, query: missingQuery }), [])
    assert.deepEqual(deliverables(ctx, { query: missingQuery }), [])
  } finally {
    db.prepare = origPrepare
    JSON.parse = origJsonParse
  }

  assert.equal(
    hubStateTitleLookups,
    0,
    'non-matching query must not invoke getStatesByKeys for ticket titles',
  )
  assert.equal(jsonParseCalls, 0, 'non-matching query must not invoke JSON.parse in JS')
})

test('Conjunctive kind + query and bounded project/role + query/kind preserve single-ticket PR inheritance and cross-ticket PR merges', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  let now = 1_760_200_000_000
  const projects: ProjectConfig[] = [
    { id: 'proj-apollo', name: 'Apollo Frontend', kind: 'local', path: '/tmp/apollo' },
    { id: 'proj-zeus', name: 'Zeus Backend', kind: 'local', path: '/tmp/zeus' },
  ]

  const addTicket = (id: string, shortName: string, placement: Record<string, unknown>) => {
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
       VALUES (?, ?, '{}', '[]', '{}', ?, ?)`,
    ).run(id, shortName, JSON.stringify(placement), (now += 10))
  }

  const addAssign = (id: string, ticketId: string, role = 'work') => {
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES (?, ?, ?, 'done', '', ?)`,
    ).run(id, ticketId, role, (now += 10))
  }

  // Case A: Single-ticket PR inheritance where R1 has PR (no kind) and R2 has kind='document' (no PR).
  // Matches { kind: 'document', query: 'pull/501' }.
  addTicket('T-INH-DOC', 't-inh-doc', {
    initiator: 'alice',
    role: 'coder',
    projectId: 'proj-apollo',
  })
  addAssign('A-INH-DOC-1', 'T-INH-DOC', 'coder')
  addAssign('A-INH-DOC-2', 'T-INH-DOC', 'coder')
  insertReport(db, {
    ticketId: 'T-INH-DOC',
    assignmentId: 'A-INH-DOC-1',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'opened pr',
      pr: 'https://github.com/org/repo/pull/501',
    },
    at: (now += 100),
  })
  insertReport(db, {
    ticketId: 'T-INH-DOC',
    assignmentId: 'A-INH-DOC-2',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'finalized doc',
      deliverable: { kind: 'document', title: 'Inherited PR Spec Doc', body: 'design spec body' },
    },
    at: (now += 100),
  })

  // Case B: Single-ticket PR inheritance where R1 has PR + kind='document' and R2 inherits PR (inferred kind='pr').
  // Matches { kind: 'pr', query: 'pull/503' }.
  addTicket('T-INH-PR', 't-inh-pr', { initiator: 'alice', role: 'coder', projectId: 'proj-apollo' })
  addAssign('A-INH-PR-1', 'T-INH-PR', 'coder')
  addAssign('A-INH-PR-2', 'T-INH-PR', 'coder')
  insertReport(db, {
    ticketId: 'T-INH-PR',
    assignmentId: 'A-INH-PR-1',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'draft doc with pr',
      pr: 'https://github.com/org/repo/pull/503',
      deliverable: { kind: 'document', title: 'Draft Doc 503', body: 'draft' },
    },
    at: (now += 100),
  })
  insertReport(db, {
    ticketId: 'T-INH-PR',
    assignmentId: 'A-INH-PR-2',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'finalized pr',
      deliverable: { title: 'Inherited PR 503 Final', body: 'ready to merge' },
    },
    at: (now += 100),
  })

  // Case C: Cross-ticket PR merge where T-PR-OLD has kind='document', different project/role, and unique file,
  // while T-PR-NEW has kind='pr', projectId='proj-apollo', role='coder', and no file.
  // Tests:
  // - { kind: 'pr', query: 'sibling-only-502.ts' } (bounded & unbounded)
  // - { project: 'proj-apollo', query: 'sibling-only-502.ts', limit: 10 }
  // - { role: 'coder', query: 'sibling-only-502.ts', limit: 10 }
  const sharedPr502 = 'https://github.com/org/repo/pull/502'
  addTicket('T-PR-OLD', 't-pr-old', { initiator: 'alice', role: 'planner', projectId: 'proj-zeus' })
  addAssign('A-PR-OLD', 'T-PR-OLD', 'planner')
  insertReport(db, {
    ticketId: 'T-PR-OLD',
    assignmentId: 'A-PR-OLD',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'old sibling',
      pr: sharedPr502,
      files: ['src/sibling-only-502.ts'],
      deliverable: { kind: 'document', title: 'Sibling 502 Doc', body: 'sibling notes' },
    },
    at: (now += 100),
  })
  addTicket('T-PR-NEW', 't-pr-new', { initiator: 'alice', role: 'coder', projectId: 'proj-apollo' })
  addAssign('A-PR-NEW', 'T-PR-NEW', 'coder')
  insertReport(db, {
    ticketId: 'T-PR-NEW',
    assignmentId: 'A-PR-NEW',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'new sibling',
      pr: `${sharedPr502}/files`,
      deliverable: { title: 'Merged PR 502 Headline', body: 'merged headline' },
    },
    at: (now += 100),
  })

  // Case D: Cross-ticket PR merge where newer ticket has kind='pr' and no project, while older sibling
  // has kind='document' and projectId='proj-apollo'. Tests { project: 'proj-apollo', kind: 'pr', limit: 10 }.
  const sharedPr504 = 'https://github.com/org/repo/pull/504'
  addTicket('T-PR504-OLD', 't-pr504-old', {
    initiator: 'alice',
    role: 'planner',
    projectId: 'proj-apollo',
  })
  addAssign('A-PR504-OLD', 'T-PR504-OLD', 'planner')
  insertReport(db, {
    ticketId: 'T-PR504-OLD',
    assignmentId: 'A-PR504-OLD',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'older sibling with project',
      pr: sharedPr504,
      deliverable: { kind: 'document', title: 'PR 504 Plan Doc', body: 'plan doc' },
    },
    at: (now += 100),
  })
  addTicket('T-PR504-NEW', 't-pr504-new', { initiator: 'alice', role: 'coder' })
  addAssign('A-PR504-NEW', 'T-PR504-NEW', 'coder')
  insertReport(db, {
    ticketId: 'T-PR504-NEW',
    assignmentId: 'A-PR504-NEW',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'newer sibling without project',
      pr: sharedPr504,
      deliverable: { title: 'PR 504 Implementation', body: 'impl' },
    },
    at: (now += 100),
  })

  // Case E: Cross-ticket PR merge where newer ticket has placement.scope ('org/repo') without
  // projectId (partial project metadata), while older sibling has kind='document' and
  // projectId='proj-apollo'. Tests bounded/unbounded parity for:
  // - { project: 'proj-apollo', kind: 'pr', limit: 10 }
  // - { project: 'proj-apollo', role: 'coder', kind: 'pr', limit: 10 }
  // - { project: 'org/repo', limit: 10 } (direct partial-project match without role filter)
  const sharedPr603 = 'https://github.com/org/repo/pull/603'
  addTicket('T-PR603-OLD', 't-pr603-old', {
    initiator: 'alice',
    role: 'planner',
    projectId: 'proj-apollo',
  })
  addAssign('A-PR603-OLD', 'T-PR603-OLD', 'planner')
  insertReport(db, {
    ticketId: 'T-PR603-OLD',
    assignmentId: 'A-PR603-OLD',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'older sibling with proj-apollo',
      pr: sharedPr603,
      deliverable: { kind: 'document', title: 'PR 603 Plan Doc', body: 'plan doc 603' },
    },
    at: (now += 100),
  })
  addTicket('T-PR603-NEW', 't-pr603-new', {
    initiator: 'alice',
    role: 'coder',
    scope: 'org/repo',
  })
  addAssign('A-PR603-NEW', 'T-PR603-NEW', 'coder')
  insertReport(db, {
    ticketId: 'T-PR603-NEW',
    assignmentId: 'A-PR603-NEW',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'newer sibling with scope only',
      pr: sharedPr603,
      deliverable: { title: 'PR 603 Implementation', body: 'impl 603' },
    },
    at: (now += 100),
  })

  const ctx = { db, now: () => now + 1000, projects }

  for (const limit of [undefined, 10]) {
    const inhDoc = deliverables(ctx, { kind: 'document', query: 'pull/501', limit })
    assert.equal(inhDoc.length, 1, `expected inherited document PR match (limit=${limit})`)
    assert.equal(inhDoc[0].ticketId, 'T-INH-DOC')
    assert.equal(inhDoc[0].kind, 'document')
    assert.equal(inhDoc[0].pr, 'https://github.com/org/repo/pull/501')

    const inhPr = deliverables(ctx, { kind: 'pr', query: 'pull/503', limit })
    assert.equal(inhPr.length, 1, `expected inherited pr kind match (limit=${limit})`)
    assert.equal(inhPr[0].ticketId, 'T-INH-PR')
    assert.equal(inhPr[0].kind, 'pr')
    assert.equal(inhPr[0].pr, 'https://github.com/org/repo/pull/503')

    const mergedKindQuery = deliverables(ctx, {
      kind: 'pr',
      query: 'sibling-only-502.ts',
      limit,
    })
    assert.equal(
      mergedKindQuery.length,
      1,
      `expected cross-ticket kind+query match (limit=${limit})`,
    )
    assert.equal(mergedKindQuery[0].ticketId, 'T-PR-NEW')
    assert.equal(mergedKindQuery[0].kind, 'pr')
    assert.deepEqual(mergedKindQuery[0].files, ['src/sibling-only-502.ts'])

    const mergedProjectQuery = deliverables(ctx, {
      project: 'proj-apollo',
      query: 'sibling-only-502.ts',
      limit,
    })
    assert.equal(
      mergedProjectQuery.length,
      1,
      `expected cross-ticket project+query match (limit=${limit})`,
    )
    assert.equal(mergedProjectQuery[0].ticketId, 'T-PR-NEW')
    assert.equal(mergedProjectQuery[0].projectId, 'proj-apollo')

    const mergedRoleQuery = deliverables(ctx, {
      role: 'coder',
      query: 'sibling-only-502.ts',
      limit,
    })
    assert.equal(
      mergedRoleQuery.length,
      1,
      `expected cross-ticket role+query match (limit=${limit})`,
    )
    assert.equal(mergedRoleQuery[0].ticketId, 'T-PR-NEW')
    assert.equal(mergedRoleQuery[0].role, 'coder')

    const mergedProjectKind = deliverables(ctx, {
      project: 'proj-apollo',
      kind: 'pr',
      limit,
    })
    assert.ok(
      mergedProjectKind.some((d) => d.ticketId === 'T-PR504-NEW' && d.projectId === 'proj-apollo'),
      `expected cross-ticket project+kind PR match (limit=${limit})`,
    )
    assert.ok(
      mergedProjectKind.some(
        (d) =>
          d.ticketId === 'T-PR603-NEW' && d.project === 'org/repo' && d.projectId === 'proj-apollo',
      ),
      `expected partial-project (scope-only) cross-ticket project+kind PR match (limit=${limit})`,
    )

    const mergedProjectRoleKind = deliverables(ctx, {
      project: 'proj-apollo',
      role: 'coder',
      kind: 'pr',
      limit,
    })
    assert.ok(
      mergedProjectRoleKind.some(
        (d) =>
          d.ticketId === 'T-PR603-NEW' &&
          d.role === 'coder' &&
          d.project === 'org/repo' &&
          d.projectId === 'proj-apollo',
      ),
      `expected partial-project (scope-only) cross-ticket project+role+kind PR match (limit=${limit})`,
    )

    const directScopeProject = deliverables(ctx, {
      project: 'org/repo',
      limit,
    })
    assert.ok(
      directScopeProject.some((d) => d.ticketId === 'T-PR603-NEW' && d.project === 'org/repo'),
      `expected direct partial-project match without role filter (limit=${limit})`,
    )
  }
})

test('Non-ASCII / Chinese query avoids 2x full-table scan and empty/undefined bodies deduplicate identically', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  assert.equal(canPushDeliverableQueryPreFilter('架构设计'), false)
  assert.equal(canPushDeliverableQueryPreFilter('architecture-spec'), true)
  assert.equal(
    canPushDeliverableQueryPreFilter(
      'ascii',
      Array.from({ length: 501 }, (_, i) => `proj-${i}`),
    ),
    false,
  )

  const now = 1_760_300_000_000
  db.exec('BEGIN')
  const insTicket = db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
     VALUES (?, ?, '{}', '[]', '{}', ?, ?)`,
  )
  const insAssign = db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES (?, ?, 'work', 'done', '', ?)`,
  )
  for (let i = 0; i < 60; i++) {
    const tid = `T-ZH-${i}`
    const aid = `A-ZH-${i}`
    insTicket.run(tid, `zh-${i}`, JSON.stringify({ role: 'coder', project: 'proj-zh' }), now + i)
    insAssign.run(aid, tid, now + i)
    insertReport(db, {
      ticketId: tid,
      assignmentId: aid,
      origin: 'role',
      status: 'ready',
      data: {
        status: 'ready',
        summary: `done ${i}`,
        deliverable: {
          kind: 'document',
          title: i === 25 ? '核心架构设计文档' : `Routine Report ${i}`,
          body: i === 25 ? '系统架构设计说明' : `Body ${i}`,
        },
      },
      at: now + i * 10,
    })
  }
  db.exec('COMMIT')

  let ticketHydrationQueries = 0
  const origPrepare = db.prepare.bind(db)
  db.prepare = ((sql: string) => {
    if (sql.includes('AND r.ticket_id IN (')) {
      ticketHydrationQueries++
    }
    return origPrepare(sql)
  }) as typeof db.prepare

  try {
    const ctx = { db, now: () => now + 100_000 }
    const unbounded = deliverables(ctx, { query: '架构设计' })
    assert.equal(unbounded.length, 1)
    assert.equal(unbounded[0].ticketId, 'T-ZH-25')

    const bounded = deliverables(ctx, { query: '架构设计', limit: 20 })
    assert.equal(bounded.length, 1)
    assert.equal(bounded[0].ticketId, 'T-ZH-25')
  } finally {
    db.prepare = origPrepare
  }

  assert.equal(
    ticketHydrationQueries,
    0,
    'non-ASCII query must not trigger a second table scan via listDeliverableReportRowsForTickets',
  )

  // Empty string body and undefined body must deduplicate identically in mergeDeliverablesByPr.
  const baseItem: DeliverableView = {
    reportId: 101,
    ticketId: 'T-DEDUP',
    ticketTitle: 'Dedup Ticket',
    assignmentId: 'A-1',
    sourceSession: { kind: 'ticket', ticketId: 'T-DEDUP' },
    status: 'ready',
    kind: 'document',
    title: 'Same Title',
    hasBody: false,
    links: [],
    at: now + 200,
  }
  const deduped = mergeDeliverablesByPr([
    { ...baseItem, reportId: 102, body: '' },
    { ...baseItem, reportId: 101, body: undefined },
  ])
  assert.equal(deduped.length, 1)
})
