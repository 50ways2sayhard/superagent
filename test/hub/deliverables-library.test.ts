// Tests for P8b: Cross-Ticket Deliverables Library enrichment (project, plan, sourceSession),
// defensive `handoff` exclusion, and server-side filtering via `hub.deliverables(filter)` and HTTP API.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { SourceEvent } from '../../src/domain/source.ts'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { upsertPlanArtifact } from '../../src/hub/repos/plans.ts'
import { insertReport } from '../../src/hub/repos/assignments.ts'
import type {
  Candidate,
  MainSession,
  RelayCard,
  Route,
} from '../../src/hub/session/main-session.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import type { ProjectConfig, RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { defaultClientSources, ScriptedAgent, tempDbPath } from '../support/fakes.ts'

class ScriptedMainSession implements MainSession {
  engine!: SessionEngine
  routeRole = 'coder'
  routeProject?: string
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    return candidates.map((c) => ({
      triggerId: c.triggerId,
      decision: 'accept' as const,
      role: this.routeRole,
      ...(this.routeProject ? { project: this.routeProject } : {}),
    }))
  }
  async relay(card: RelayCard): Promise<void> {
    const ctx = this.engine.reportContext(card.reportId)
    if (!('error' in ctx)) this.engine.deliver(card.reportId, ctx.summary ?? ctx.status)
  }
}

class ScriptedRoleSessions implements RoleSessions {
  engine!: RoleEngine
  handler: (engine: RoleEngine, card: RoleCard) => void
  constructor(handler: (engine: RoleEngine, card: RoleCard) => void) {
    this.handler = handler
  }
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
    this.handler(this.engine, card)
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
]

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    prompt: 'Write code.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
  {
    name: 'writer',
    prompt: 'Write docs.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
]

const cliAsk = (requestId: string, text: string, project?: string): SourceEvent =>
  ({
    source: 'cli',
    kind: 'ask',
    requestId,
    login: 'alice',
    text,
    ...(project ? { project } : {}),
  }) as SourceEvent

test('Deliverables library enriches project/plan/sourceSession, excludes handoffs, and supports server-side filters', async (t) => {
  const dbPath = tempDbPath()
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-deliv-lib-'))
  const alphaDir = mkdtempSync(join(tmpdir(), 'sa-alpha-'))
  const betaDir = mkdtempSync(join(tmpdir(), 'sa-beta-'))
  const projects: ProjectConfig[] = [
    { id: 'proj_alpha', name: 'alpha', kind: 'local', path: alphaDir },
    { id: 'proj_beta', name: 'beta', kind: 'local', path: betaDir },
  ]
  let now = 1_700_000_000_000

  const main = new ScriptedMainSession()
  const stepOutcomes: Record<
    string,
    { role: string; report: Parameters<RoleEngine['report']>[2] }
  > = {}
  let nextHandler: ((engine: RoleEngine, card: RoleCard) => void) | undefined
  const roleSessions = new ScriptedRoleSessions((engine, card) => {
    if (nextHandler) {
      nextHandler(engine, card)
      return
    }
    if (card.kind !== 'dispatch') return
    const ctx = engine.ticketContext(card.ticketId)
    if (!('error' in ctx) && ctx.planId) {
      const outcome = ctx.shortName.endsWith('-s1')
        ? stepOutcomes.doc
        : ctx.shortName.endsWith('-s2')
          ? stepOutcomes.handoff
          : undefined
      if (outcome) {
        engine.report(card.ticketId, card.role, outcome.report)
        return
      }
    }
    engine.report(card.ticketId, card.role, { status: 'ready', summary: 'default' })
  })

  const hub = openHub({
    dbPath,
    now: () => (now += 1000),
    allowlist: ['alice'],
    sources: [],
    clientSources: defaultClientSources(),
    mainSession: main,
    roleSessions,
    executor: new Runner({
      agents: {
        'w-coder': new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }]),
      },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    projects,
  })
  t.after(() => hub.close())

  const clientApiHandlers = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => clientApiHandlers.clientApi(req, res))
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => srv.close())
  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}`
  const token = hub.users.add('alice', { admin: true })
  const api = async (body?: unknown) => {
    const res = await fetch(`${baseUrl}/api/v1/deliverables`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(body ?? {}),
    })
    return {
      status: res.status,
      data: (await res.json()) as { deliverables?: Array<Record<string, unknown>>; error?: string },
    }
  }

  // 1. Standalone ticket deliverable in project `alpha` by `writer`.
  main.routeRole = 'writer'
  main.routeProject = 'alpha'
  nextHandler = (engine, card) => {
    if (card.kind !== 'dispatch') return
    engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary: 'Delivered auth audit',
      deliverable: {
        kind: 'report',
        title: 'Auth Audit Report',
        body: 'Security findings for alpha.',
      },
    })
  }
  hub.receive(cliAsk('req-alpha-1', '@alpha produce auth audit'))
  await hub.drain()
  const alphaTicket = hub.tickets().find((x) => x.project === 'alpha')!
  assert.ok(alphaTicket)

  // 2. Plan in project `beta` with one formal document step and one internal handoff step.
  nextHandler = undefined
  stepOutcomes.doc = {
    role: 'coder',
    report: {
      status: 'ready',
      summary: 'Done doc step',
      deliverable: {
        kind: 'document',
        title: 'Beta API Spec',
        body: 'OpenAPI spec for beta rollout.',
      },
    },
  }
  stepOutcomes.handoff = {
    role: 'coder',
    report: {
      status: 'ready',
      summary: 'Internal coordination only',
      deliverable: {
        kind: 'handoff',
        title: 'Internal Handoff',
        body: 'Should stay hidden from library.',
      },
    },
  }
  const planRes = hub.createPlan({
    title: 'Beta Rollout',
    slug: 'beta-rollout',
    summary: 'Roll out beta API',
    project: 'beta',
    initiator: 'alice',
    steps: [
      { stepKey: 's1', title: 'Doc Step', role: 'coder' },
      { stepKey: 's2', title: 'Handoff Step', role: 'coder', dependsOn: ['s1'] },
    ],
  })
  assert.equal(planRes.ok, true)
  const planId = planRes.plan.id
  const execRes = hub.executePlan(planId, { mode: 'auto', by: { login: 'alice', admin: true } })
  assert.equal(execRes.ok, true)
  await hub.drain()

  const s1Ticket = hub.tickets().find((x) => x.planId === planId && x.shortName.endsWith('-s1'))!
  assert.ok(s1Ticket)

  // 3. Seed curated plan artifacts: one without sourceTicketId (`plan` sourceSession),
  // one with sourceTicketId (`ticket` sourceSession), and one malformed `handoff` curated row.
  const db = openStore(dbPath)
  upsertPlanArtifact(db, {
    planId,
    key: 'plan-wide-spec',
    kind: 'document',
    title: 'Curated Rollout Plan',
    body: 'Global curated checklist.',
    role: 'writer',
    at: (now += 1000),
  })
  upsertPlanArtifact(db, {
    planId,
    key: 'ticket-backed-spec',
    kind: 'document',
    title: 'Ticket Backed Curated Doc',
    body: 'Linked back to step ticket.',
    sourceTicketId: s1Ticket.id,
    role: 'coder',
    at: (now += 1000),
  })
  // Defensive handoff row directly in DB report table to ensure library never leaks handoffs.
  insertReport(db, {
    ticketId: alphaTicket.id,
    assignmentId: `A-direct-${alphaTicket.id}-extra`,
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'Raw handoff',
      deliverable: { kind: 'handoff', title: 'Hidden Handoff', body: 'internal' },
    },
    at: (now += 1000),
  })
  db.close()

  // Verify enrichment on full library view.
  const all = hub.deliverables()
  assert.ok(
    !all.some((d) => d.kind === 'handoff'),
    'handoff must be excluded from cross-ticket library',
  )
  assert.ok(!all.some((d) => d.title === 'Internal Handoff' || d.title === 'Hidden Handoff'))

  const auth = all.find((d) => d.title === 'Auth Audit Report')!
  assert.equal(auth.project, 'alpha')
  assert.equal(auth.projectId, 'proj_alpha')
  assert.equal(auth.planId, undefined)
  assert.deepEqual(auth.sourceSession, { kind: 'ticket', ticketId: alphaTicket.id })

  const betaDoc = all.find((d) => d.title === 'Beta API Spec')!
  assert.equal(betaDoc.project, 'beta')
  assert.equal(betaDoc.projectId, 'proj_beta')
  assert.equal(betaDoc.planId, planId)
  assert.equal(betaDoc.planSlug, 'beta-rollout')
  assert.equal(betaDoc.planTitle, 'Beta Rollout')
  assert.deepEqual(betaDoc.sourceSession, { kind: 'ticket', ticketId: betaDoc.ticketId })

  const planWide = all.find((d) => d.title === 'Curated Rollout Plan')!
  assert.equal(planWide.project, 'beta')
  assert.equal(planWide.projectId, 'proj_beta')
  assert.equal(planWide.planId, planId)
  assert.equal(planWide.planSlug, 'beta-rollout')
  assert.equal(planWide.curated, true)
  assert.deepEqual(planWide.sourceSession, { kind: 'plan', planId, planSlug: 'beta-rollout' })

  const ticketBacked = all.find((d) => d.title === 'Ticket Backed Curated Doc')!
  assert.equal(ticketBacked.project, 'beta')
  assert.deepEqual(ticketBacked.sourceSession, { kind: 'ticket', ticketId: s1Ticket.id })

  // Verify server-side filter APIs.
  assert.equal(hub.deliverables({ project: 'alpha' }).length, 1)
  assert.equal(hub.deliverables({ project: 'proj_alpha' }).length, 1)
  assert.equal(hub.deliverables({ role: 'writer' }).length, 2)
  assert.equal(hub.deliverables({ kind: 'report' }).length, 1)
  assert.equal(hub.deliverables({ planId }).length, 3)
  assert.equal(hub.deliverables({ curated: true }).length, 2)
  assert.equal(hub.deliverables({ query: 'openapi' }).length, 1)
  assert.equal(hub.deliverables({ limit: 2 }).length, 2)
  assert.equal(hub.deliverables(alphaTicket.id).length, 1)

  const byProject = await api({ project: 'beta' })
  assert.equal(byProject.status, 200)
  assert.equal(byProject.data.deliverables!.length, 3)

  const byQuery = await api({ q: 'checklist', curated: 'true' })
  assert.equal(byQuery.status, 200)
  assert.equal(byQuery.data.deliverables!.length, 1)
  assert.equal(byQuery.data.deliverables![0].title, 'Curated Rollout Plan')

  const byKind = await api({ kind: ['report', 'document'], limit: 2 })
  assert.equal(byKind.status, 200)
  assert.equal(byKind.data.deliverables!.length, 2)

  const byTicket = await api({ ticketId: alphaTicket.id })
  assert.equal(byTicket.status, 200)
  assert.equal(byTicket.data.deliverables!.length, 1)
  assert.equal(byTicket.data.deliverables![0].title, 'Auth Audit Report')

  const badKind = await api({ kind: 'bogus' })
  assert.equal(badKind.status, 400)
  const badPlanId = await api({ planId: 'abc' })
  assert.equal(badPlanId.status, 400)
  const badLimit = await api({ limit: 0 })
  assert.equal(badLimit.status, 400)
})
