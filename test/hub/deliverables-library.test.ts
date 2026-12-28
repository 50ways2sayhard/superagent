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
import { openStore, type Db } from '../../src/hub/store/db.ts'
import { listAllPlanArtifacts, upsertPlanArtifact } from '../../src/hub/repos/plans.ts'
import { insertReport, listDeliverableReportRows } from '../../src/hub/repos/assignments.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import {
  deliverables,
  planArtifactToDeliverableView,
  type DeliverableFilter,
  type DeliverableView,
} from '../../src/hub/inspect/views.ts'
import { getPlanDetail } from '../../src/hub/orchestration/plans/plans.ts'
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

function seedScalableDeliverablesDb(
  ticketCount: number,
  curatedCount: number,
): { db: Db; planIds: number[] } {
  const db = openStore(':memory:')
  const planCount = 10
  let now = 1_700_000_000_000
  const planIds: number[] = []

  for (let p = 0; p < planCount; p++) {
    const initiator = p % 2 === 0 ? 'alice' : 'bob'
    const res = db
      .prepare(
        `INSERT INTO plan (session_id, slug, title, summary, body_markdown, status, project_id, project_name, initiator, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, 2, ?, ?, ?, ?, ?)`,
      )
      .run(
        `sess-${p}`,
        `plan-${p}`,
        `Plan ${p}`,
        `Summary ${p}`,
        `Body ${p}`,
        `proj_${p % 3}`,
        `project-${p % 3}`,
        initiator,
        now,
        now,
      )
    planIds.push(Number(res.lastInsertRowid))
  }

  const ticketIdsByPlan = new Map<number, string[]>()
  const reportIdsByTicket = new Map<string, number[]>()

  for (let i = 0; i < ticketCount; i++) {
    const planId = planIds[i % planCount]
    const initiator = i % 2 === 0 ? 'alice' : 'bob'
    const ticketId = `T-${String(i).padStart(4, '0')}`
    const placement = JSON.stringify({
      role: i % 2 === 0 ? 'coder' : 'writer',
      projectId: `proj_${i % 3}`,
      project: `project-${i % 3}`,
      initiator,
    })
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at, plan_id)
       VALUES (?, ?, '{}', '[]', '{}', ?, ?, ?)`,
    ).run(ticketId, `t-${i}`, placement, now, planId)
    setState(db, `ticket_title:${ticketId}`, `Ticket Title ${i}`)

    const list = ticketIdsByPlan.get(planId) ?? []
    list.push(ticketId)
    ticketIdsByPlan.set(planId, list)

    const repIds: number[] = []
    for (let r = 0; r < 2; r++) {
      const assignmentId = `A-${ticketId}-${r}`
      db.prepare(
        `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
         VALUES (?, ?, 'work', 'done', '', ?)`,
      ).run(assignmentId, ticketId, (now += 10))
      const repId = insertReport(db, {
        ticketId,
        assignmentId,
        origin: 'role',
        status: 'ready',
        data: {
          status: 'ready',
          summary: `Summary ${i}-${r}`,
          deliverable: {
            kind: r === 0 ? 'document' : 'report',
            title: `Deliverable ${i}-${r}`,
            body: `Detailed deliverable body for ticket ${i} run ${r}.`,
            links: [`https://example.com/${i}/${r}`],
          },
          files: [`src/file-${i}-${r}.ts`],
        },
        at: (now += 10),
      })
      repIds.push(repId)
    }
    reportIdsByTicket.set(ticketId, repIds)
  }

  for (let c = 0; c < curatedCount; c++) {
    const planId = planIds[c % planCount]
    const planTickets = ticketIdsByPlan.get(planId)!
    const sourceTicketId = planTickets[c % planTickets.length]
    const sourceReportId = reportIdsByTicket.get(sourceTicketId)![0]
    upsertPlanArtifact(db, {
      planId,
      key: `artifact-${c}`,
      kind: 'document',
      title: `Curated Artifact ${c}`,
      body: `Curated body ${c}`,
      sourceTicketId,
      sourceReportId,
      role: c % 2 === 0 ? 'coder' : 'writer',
      at: (now += 10),
    })
  }

  return { db, planIds }
}

function instrumentDb<T>(
  db: Db,
  fn: () => T,
): {
  result: T
  totalQueries: number
  singleTitleGets: number
  titleQueries: number
  titleKeysQueried: number
  reportRowsLoaded: number
  artifactRowsLoaded: number
  fullArtifactSelects: number
} {
  let totalQueries = 0
  let singleTitleGets = 0
  let titleQueries = 0
  let titleKeysQueried = 0
  let reportRowsLoaded = 0
  let artifactRowsLoaded = 0
  let fullArtifactSelects = 0

  const origPrepare = db.prepare.bind(db)
  db.prepare = ((sql: string) => {
    const stmt = origPrepare(sql)
    const origAll = stmt.all.bind(stmt)
    const origGet = stmt.get.bind(stmt)
    stmt.all = ((...params: unknown[]) => {
      totalQueries++
      if (sql.includes('hub_state')) {
        let matchedTitle = false
        for (const p of params) {
          const s = String(p)
          if (s.startsWith('ticket_title:')) {
            matchedTitle = true
            titleKeysQueried++
          } else if (s.includes('ticket\\_title:')) {
            matchedTitle = true
          }
        }
        if (matchedTitle) titleQueries++
      }
      if (/SELECT\s+pa\.\*/i.test(sql)) fullArtifactSelects++
      const rows = origAll(...(params as Parameters<typeof origAll>))
      if (/\bFROM\s+report\b/i.test(sql)) reportRowsLoaded += rows.length
      if (/\bFROM\s+plan_artifact\b/i.test(sql)) artifactRowsLoaded += rows.length
      return rows
    }) as typeof stmt.all
    stmt.get = ((...params: unknown[]) => {
      totalQueries++
      if (sql.includes('hub_state') && params.some((p) => String(p).startsWith('ticket_title:'))) {
        singleTitleGets++
        titleQueries++
        for (const p of params) {
          if (String(p).startsWith('ticket_title:')) titleKeysQueried++
        }
      }
      return origGet(...(params as Parameters<typeof origGet>))
    }) as typeof stmt.get
    return stmt
  }) as Db['prepare']

  try {
    const result = fn()
    return {
      result,
      totalQueries,
      singleTitleGets,
      titleQueries,
      titleKeysQueried,
      reportRowsLoaded,
      artifactRowsLoaded,
      fullArtifactSelects,
    }
  } finally {
    db.prepare = origPrepare
  }
}

test('Deliverables SQL pushdown matches full-scan parity across planId, curated, initiator, limit, PR inheritance, PR merge collapsing, handoffs, and legacy DBs', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  let now = 1_700_000_000_000
  const insertPlanRow = (opts: {
    slug: string
    title: string
    initiator: string
    projectId?: string | null
    projectName?: string | null
  }) => {
    const res = db
      .prepare(
        `INSERT INTO plan (session_id, slug, title, summary, body_markdown, status, project_id, project_name, initiator, created_at, updated_at)
         VALUES (?, ?, ?, 'sum', 'body', 2, ?, ?, ?, ?, ?)`,
      )
      .run(
        `sess-${opts.slug}`,
        opts.slug,
        opts.title,
        opts.projectId ?? null,
        opts.projectName ?? null,
        opts.initiator,
        now,
        now,
      )
    return Number(res.lastInsertRowid)
  }

  const planA = insertPlanRow({
    slug: 'plan-a',
    title: 'Plan A',
    initiator: '  alice  ',
    projectId: null,
    projectName: null,
  })
  const planB = insertPlanRow({
    slug: 'plan-b',
    title: 'Plan B',
    initiator: 'bob',
    projectId: 'proj_beta',
    projectName: 'beta',
  })

  const addTicket = (opts: {
    id: string
    planId?: number | null
    placement?: string | null
    mandate?: Record<string, unknown>
    title?: string
  }) => {
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at, plan_id)
       VALUES (?, ?, '{}', '[]', ?, ?, ?, ?)`,
    ).run(
      opts.id,
      opts.id.toLowerCase(),
      JSON.stringify(opts.mandate ?? {}),
      opts.placement ?? null,
      now,
      opts.planId ?? null,
    )
    if (opts.title) setState(db, `ticket_title:${opts.id}`, opts.title)
  }

  const addReadyReport = (
    ticketId: string,
    assignmentSuffix: string,
    data: Record<string, unknown>,
    at: number,
  ) => {
    const assignmentId = `A-${ticketId}-${assignmentSuffix}`
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES (?, ?, 'work', 'done', '', ?)`,
    ).run(assignmentId, ticketId, at)
    return insertReport(db, {
      ticketId,
      assignmentId,
      origin: 'role',
      status: 'ready',
      data: { status: 'ready', summary: 'ok', ...data },
      at,
    })
  }

  // 1. Non-longLived ticket whose earlier report has a PR (farther back in time) and newer report omits PR.
  addTicket({
    id: 'T-INHERIT',
    planId: planA,
    placement: JSON.stringify({
      role: 'coder',
      projectId: 'proj_alpha',
      project: 'alpha',
      initiator: '  alice  ',
    }),
    title: 'PR Inheritance Ticket',
  })
  addReadyReport(
    'T-INHERIT',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/42',
      deliverable: { title: 'Initial PR', body: 'Opened PR' },
    },
    (now += 100),
  )

  // 2. Source ticket for curated artifact (provides project/links/files enrichment to planA with NULL project).
  addTicket({
    id: 'T-CURATED-SRC',
    planId: planA,
    placement: JSON.stringify({
      role: 'coder',
      projectId: 'proj_alpha',
      project: 'alpha',
      initiator: 'alice',
    }),
    title: 'Curated Source Ticket',
  })
  const curatedSourceReportId = addReadyReport(
    'T-CURATED-SRC',
    '1',
    {
      deliverable: {
        kind: 'document',
        title: 'Raw Source Doc',
        body: 'Raw body',
        links: ['https://example.com/from-report'],
      },
      files: ['docs/spec.md'],
    },
    (now += 100),
  )

  // 3. Multiple tickets sharing the same normalized PR (tests mergeDeliverablesByPr collapsing with limit).
  for (let i = 0; i < 4; i++) {
    const id = `T-SHARED-PR-${i}`
    addTicket({
      id,
      planId: planA,
      placement: JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
      title: `Shared PR ${i}`,
    })
    addReadyReport(
      id,
      '1',
      {
        pr:
          i % 2 === 0
            ? 'https://github.com/org/repo/pull/99'
            : 'https://GITHUB.COM/org/repo/pull/99/files',
        deliverable: {
          title: `Shared PR Deliverable ${i}`,
          body: `shared-pr body ${i}`,
          links: [`https://example.com/shared-${i}`],
        },
      },
      (now += 100),
    )
  }

  // 4. Ticket in planB for bob + malformed placements to verify SQL initiator parity.
  addTicket({
    id: 'T-BOB-1',
    planId: planB,
    placement: JSON.stringify({
      role: 'writer',
      projectId: 'proj_beta',
      project: 'beta',
      initiator: 'bob',
    }),
    title: 'Bob Ticket',
  })
  addReadyReport(
    'T-BOB-1',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/777/files',
      deliverable: {
        kind: 'report',
        title: 'Bob PR Report',
        body: 'Bob report',
        links: ['https://example.com/bob'],
      },
      files: ['bob.md'],
    },
    (now += 100),
  )

  addTicket({
    id: 'T-BAD-JSON',
    planId: planA,
    placement: '{not-valid-json',
    title: 'Bad JSON Placement',
  })
  addReadyReport(
    'T-BAD-JSON',
    '1',
    { deliverable: { kind: 'document', title: 'Bad JSON Doc', body: 'body' } },
    (now += 100),
  )

  addTicket({
    id: 'T-NUM-INITIATOR',
    planId: planA,
    placement: JSON.stringify({ role: 'coder', initiator: 12345 }),
    title: 'Numeric Initiator',
  })
  addReadyReport(
    'T-NUM-INITIATOR',
    '1',
    { deliverable: { kind: 'document', title: 'Numeric Initiator Doc', body: 'body' } },
    (now += 100),
  )

  // 5. Many filler tickets in planA so bounded keyset batching spans multiple batches before hitting T-INHERIT's earlier report.
  for (let i = 0; i < 45; i++) {
    const id = `T-FILL-${i}`
    addTicket({
      id,
      planId: planA,
      placement: JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
      title: `Filler ${i}`,
    })
    addReadyReport(
      id,
      '1',
      {
        deliverable: {
          kind: 'document',
          title: `Filler Doc ${i}`,
          body: `Filler body ${i}`,
        },
      },
      (now += 10),
    )
  }

  // Newer report for T-INHERIT without a PR — must inherit PR #42 from its much older report!
  addReadyReport(
    'T-INHERIT',
    '2',
    {
      deliverable: {
        title: 'Follow-up Summary Without PR',
        body: 'Updated after review',
      },
    },
    (now += 100),
  )

  // Curated artifacts:
  // - One linked to T-CURATED-SRC (updated much later than its source report)
  upsertPlanArtifact(db, {
    planId: planA,
    key: 'curated-enriched',
    kind: 'document',
    title: 'Curated Enriched Doc',
    body: 'Curated body',
    links: ['https://example.com/from-curated'],
    sourceTicketId: 'T-CURATED-SRC',
    sourceReportId: curatedSourceReportId,
    role: 'coder',
    at: (now += 100),
  })
  // - One in planB matched only by normalized PR (no sourceTicketId)
  upsertPlanArtifact(db, {
    planId: planB,
    key: 'curated-pr-only',
    kind: 'pr',
    title: 'Curated Bob PR',
    pr: 'https://github.com/org/repo/pull/777',
    role: 'writer',
    at: (now += 100),
  })
  // - Malformed handoff curated row directly in DB (must stay excluded)
  db.prepare(
    `INSERT INTO plan_artifact (plan_id, key, kind, title, body, links_json, created_at, updated_at)
     VALUES (?, 'bad-handoff', 'handoff', 'Curated Handoff', 'hidden', '[]', ?, ?)`,
  ).run(planA, (now += 100), now)

  const ctx = { db, now: () => now }

  // Verify T-INHERIT inherited PR #42 even under small limit (bounded batching).
  const top5PlanA = deliverables(ctx, { planId: planA, limit: 5 })
  const inherited = top5PlanA.find((d) => d.ticketId === 'T-INHERIT')
  assert.ok(inherited, 'T-INHERIT should be in top 5 deliverables')
  assert.equal(inherited.pr, 'https://github.com/org/repo/pull/42')
  assert.equal(inherited.kind, 'pr')

  // Verify curated enrichment preserved links, files, project, and projectId.
  const curatedOnly = deliverables(ctx, { curated: true })
  const enriched = curatedOnly.find((d) => d.title === 'Curated Enriched Doc')!
  assert.ok(enriched)
  assert.equal(enriched.project, 'alpha')
  assert.equal(enriched.projectId, 'proj_alpha')
  assert.deepEqual(enriched.files, ['docs/spec.md'])
  assert.deepEqual(enriched.links.sort(), [
    'https://example.com/from-curated',
    'https://example.com/from-report',
  ])
  const bobCurated = curatedOnly.find((d) => d.title === 'Curated Bob PR')!
  assert.ok(bobCurated)
  assert.deepEqual(bobCurated.files, ['bob.md'])
  assert.deepEqual(bobCurated.links, ['https://example.com/bob'])

  // Verify curated: false excludes both curated artifacts AND the ticket deliverables deduplicated by them.
  const uncurated = deliverables(ctx, { curated: false })
  assert.ok(!uncurated.some((d) => d.curated))
  assert.ok(!uncurated.some((d) => d.reportId === curatedSourceReportId))
  assert.ok(!uncurated.some((d) => d.ticketId === 'T-BOB-1'))

  // Verify empty/whitespace initiator short-circuits to [].
  assert.deepEqual(deliverables(ctx, { initiator: '' }), [])
  assert.deepEqual(deliverables(ctx, { initiator: '   ' }), [])

  // Compare SQL-pushed-down deliverables against unfiltered full-scan reference across filter combinations.
  const fullScanReference = (filter: DeliverableFilter): DeliverableView[] => {
    const all = deliverables(ctx)
    const scopedInitiator = filter.initiator !== undefined ? filter.initiator.trim() : undefined
    if (scopedInitiator !== undefined) {
      if (!scopedInitiator) return []
      // For initiator-scoped queries, compare against unfiltered deliverables with initiator applied without limit.
      const unlim = deliverables(ctx, { ...filter, limit: undefined })
      return typeof filter.limit === 'number' && filter.limit > 0
        ? unlim.slice(0, Math.floor(filter.limit))
        : unlim
    }
    const filtered = all.filter((d) => {
      if (filter.planId !== undefined && d.planId !== filter.planId) return false
      if (filter.curated !== undefined && Boolean(d.curated) !== filter.curated) return false
      if (filter.project !== undefined) {
        const target = filter.project.trim().toLowerCase()
        if (
          target &&
          (d.project?.toLowerCase() ?? '') !== target &&
          (d.projectId?.toLowerCase() ?? '') !== target
        ) {
          return false
        }
      }
      if (filter.kind !== undefined) {
        const allowed = Array.isArray(filter.kind) ? filter.kind : [filter.kind]
        if (allowed.length > 0 && (!d.kind || !allowed.includes(d.kind))) return false
      }
      if (filter.query !== undefined) {
        const q = filter.query.trim().toLowerCase()
        if (q) {
          const hay = [
            d.title ?? '',
            d.body ?? '',
            d.ticketTitle ?? '',
            d.ticketId,
            d.project ?? '',
            d.role ?? '',
            d.planTitle ?? '',
            d.planSlug ?? '',
            d.kind ?? '',
            d.pr ?? '',
            d.filePath ?? '',
            ...(d.files ?? []),
            ...d.links,
          ]
            .join(' ')
            .toLowerCase()
          if (!hay.includes(q)) return false
        }
      }
      return true
    })
    return typeof filter.limit === 'number' && filter.limit > 0
      ? filtered.slice(0, Math.floor(filter.limit))
      : filtered
  }

  const filterCases: DeliverableFilter[] = [
    { planId: planA },
    { planId: planA, limit: 3 },
    { planId: planA, limit: 10 },
    { planId: planB },
    { planId: 999999 },
    { curated: true },
    { curated: true, limit: 1 },
    { curated: true, planId: planA },
    { curated: true, project: 'alpha' },
    { curated: false },
    { curated: false, limit: 3 },
    { curated: false, planId: planA, limit: 5 },
    { initiator: 'alice', limit: 5 },
    { initiator: '  alice  ', limit: 5 },
    { initiator: 'bob', limit: 5 },
    { planId: planA, curated: true, initiator: 'alice', limit: 2 },
    { planId: planA, curated: false, initiator: 'alice', limit: 5 },
    { kind: 'pr', limit: 3 },
    { query: 'shared-pr', limit: 2 },
    { project: 'alpha', limit: 5 },
    { query: 'alpha', limit: 5 },
    { query: 'docs/spec.md', limit: 5 },
    { limit: 1 },
    { limit: 2 },
    { limit: 10 },
  ]
  for (const fc of filterCases) {
    assert.deepEqual(
      deliverables(ctx, fc),
      fullScanReference(fc),
      `SQL pushdown mismatch for filter ${JSON.stringify(fc)}`,
    )
  }

  // Fractional limits in (0, 1) must safely return [] without crashing.
  assert.deepEqual(deliverables(ctx, { limit: 0.5 }), [])
  assert.deepEqual(deliverables(ctx, { curated: true, limit: 0.5 }), [])
  assert.deepEqual(deliverables(ctx, { curated: false, limit: 0.5 }), [])

  // Cross-batch shared-PR merge parity: newer ticket S2 (above Batch 1 filler) shares PR #555 with older ticket S1 (behind filler).
  const oldAt = 1_699_999_999_000
  addTicket({
    id: 'T-CROSS-PR-OLD',
    planId: planA,
    placement: JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
    title: 'Cross PR Old',
  })
  addReadyReport(
    'T-CROSS-PR-OLD',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/555',
      deliverable: {
        kind: 'pr',
        title: 'Older Cross PR Report',
        body: 'older body',
        links: ['https://example.com/cross-old'],
      },
      files: ['src/cross-old-only.ts'],
    },
    oldAt,
  )
  addTicket({
    id: 'T-CROSS-PR-NEW',
    planId: planA,
    placement: JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
    title: 'Cross PR New',
  })
  addReadyReport(
    'T-CROSS-PR-NEW',
    '1',
    {
      pr: 'https://GITHUB.COM/org/repo/pull/555/files',
      deliverable: {
        kind: 'pr',
        title: 'Newer Cross PR Report',
        body: 'newer body',
        links: ['https://example.com/cross-new'],
      },
    },
    (now += 100),
  )
  for (const fc of [{ limit: 5 }, { query: 'src/cross-old-only.ts', limit: 5 }]) {
    assert.deepEqual(
      deliverables(ctx, fc),
      fullScanReference(fc),
      `cross-batch PR merge mismatch for ${JSON.stringify(fc)}`,
    )
  }
  const crossTop = deliverables(ctx, { limit: 5 }).find((d) => d.ticketId === 'T-CROSS-PR-NEW')
  assert.ok(crossTop)
  assert.deepEqual(crossTop.files, ['src/cross-old-only.ts'])
  assert.deepEqual(crossTop.links.sort(), [
    'https://example.com/cross-new',
    'https://example.com/cross-old',
  ])

  // Curated artifact with BOTH sourceTicketId AND pr shared with a sibling ticket outside sourceTicketId.
  addTicket({
    id: 'T-CURATED-BOTH-SRC',
    planId: planA,
    placement: JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
    title: 'Curated Both Source',
  })
  const bothSrcReportId = addReadyReport(
    'T-CURATED-BOTH-SRC',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/888',
      deliverable: { title: 'Both Source', body: 'source body' },
      files: ['docs/from-src.md'],
    },
    oldAt + 1,
  )
  addTicket({
    id: 'T-CURATED-BOTH-SIB',
    planId: planA,
    placement: JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
    title: 'Curated Both Sibling',
  })
  addReadyReport(
    'T-CURATED-BOTH-SIB',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/888/files',
      deliverable: {
        title: 'Both Sibling',
        body: 'sib body',
        links: ['https://example.com/both-sib'],
      },
      files: ['docs/from-sib.md'],
    },
    oldAt + 2,
  )
  upsertPlanArtifact(db, {
    planId: planA,
    key: 'curated-both',
    kind: 'pr',
    title: 'Curated Both PR',
    pr: 'https://github.com/org/repo/pull/888',
    sourceTicketId: 'T-CURATED-BOTH-SRC',
    sourceReportId: bothSrcReportId,
    role: 'coder',
    at: (now += 100),
  })
  for (const fc of [{ curated: true }, { curated: true, limit: 5 }, { limit: 5 }]) {
    assert.deepEqual(
      deliverables(ctx, fc),
      fullScanReference(fc),
      `curated sourceTicketId+pr mismatch for ${JSON.stringify(fc)}`,
    )
  }
  const curatedBothView = deliverables(ctx, { curated: true }).find(
    (d) => d.title === 'Curated Both PR',
  )
  assert.ok(curatedBothView)
  assert.deepEqual(curatedBothView.files?.sort(), ['docs/from-sib.md', 'docs/from-src.md'])
  assert.deepEqual(curatedBothView.links, ['https://example.com/both-sib'])

  // Equal-updated_at curated tie-breaker must match JS order (pa.id ASC via negative reportId DESC).
  const tieAt = (now += 1000)
  upsertPlanArtifact(db, {
    planId: planA,
    key: 'tie-first',
    kind: 'document',
    title: 'Tie First',
    body: 'first',
    role: 'coder',
    at: tieAt,
  })
  upsertPlanArtifact(db, {
    planId: planA,
    key: 'tie-second',
    kind: 'document',
    title: 'Tie Second',
    body: 'second',
    role: 'coder',
    at: tieAt,
  })
  const tieFull = deliverables(ctx, { curated: true }).slice(0, 1)
  const tieLimited = deliverables(ctx, { curated: true, limit: 1 })
  assert.equal(tieFull[0].title, 'Tie First')
  assert.deepEqual(tieLimited, tieFull)

  // Verify planArtifactToDeliverableView fallback still works when titleState is omitted.
  const rawArtifacts = listAllPlanArtifacts(db, { planId: planA, excludeHandoff: true })
  assert.equal(rawArtifacts.length, 4)
  const enrichedRaw = rawArtifacts.find((r) => r.key === 'curated-enriched')!
  assert.ok(enrichedRaw)
  const fallbackView = planArtifactToDeliverableView(db, enrichedRaw, {
    id: enrichedRaw.planId,
    slug: enrichedRaw.planSlug,
    title: enrichedRaw.planTitle,
  })
  assert.equal(fallbackView.ticketTitle, 'Curated Source Ticket')

  // Verify legacy DB without `plan` / `plan_artifact` tables works when planId is omitted and returns [] when planId is set.
  const legacyDb = openStore(':memory:')
  t.after(() => legacyDb.close())
  legacyDb.exec('PRAGMA foreign_keys = OFF')
  legacyDb.exec(
    'DROP TABLE plan_artifact; DROP TABLE plan_step_dep; DROP TABLE plan_step; DROP TABLE plan;',
  )
  legacyDb
    .prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
       VALUES ('T-LEG', 't-leg', '{}', '[]', '{}', ?, 1000)`,
    )
    .run(JSON.stringify({ initiator: 'alice' }))
  legacyDb
    .prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES ('A-LEG-1', 'T-LEG', 'work', 'done', '', 1000)`,
    )
    .run()
  insertReport(legacyDb, {
    ticketId: 'T-LEG',
    assignmentId: 'A-LEG-1',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'ok',
      deliverable: { kind: 'document', title: 'Legacy Doc', body: 'ok' },
    },
    at: 2000,
  })
  const legacyCtx = { db: legacyDb, now: () => 3000 }
  assert.equal(deliverables(legacyCtx).length, 1)
  assert.equal(deliverables(legacyCtx, { initiator: 'alice', limit: 5 }).length, 1)
  assert.deepEqual(deliverables(legacyCtx, { planId: 1 }), [])
  assert.deepEqual(listDeliverableReportRows(legacyDb, { planId: 1 }), [])
})

test('Deliverables SQL pushdown eliminates per-artifact ticket_title N+1 queries and avoids loading all workspace reports', (t) => {
  const { db, planIds } = seedScalableDeliverablesDb(500, 100)
  t.after(() => db.close())
  const targetPlanId = planIds[0]
  const ctx = { db, now: () => 1_800_000_000_000 }

  // 1. deliverables({ planId, limit: 10 })
  const planMetrics = instrumentDb(db, () => deliverables(ctx, { planId: targetPlanId, limit: 10 }))
  assert.equal(planMetrics.result.length, 10)
  assert.ok(planMetrics.result.every((d) => d.planId === targetPlanId))
  assert.equal(
    planMetrics.singleTitleGets,
    0,
    'must not run per-artifact ticket_title getState queries',
  )
  assert.ok(
    planMetrics.titleQueries <= 4,
    `expected batched title queries <= 4, got ${planMetrics.titleQueries}`,
  )
  assert.ok(
    planMetrics.reportRowsLoaded < 200,
    `expected bounded report rows loaded (< 200 of 1000), got ${planMetrics.reportRowsLoaded}`,
  )
  assert.equal(
    planMetrics.artifactRowsLoaded,
    10,
    'must only load curated artifacts for target plan',
  )

  // 2. deliverables({ curated: true, limit: 20 })
  const curatedMetrics = instrumentDb(db, () => deliverables(ctx, { curated: true, limit: 20 }))
  assert.equal(curatedMetrics.result.length, 20)
  assert.ok(curatedMetrics.result.every((d) => d.curated === true))
  assert.equal(
    curatedMetrics.singleTitleGets,
    0,
    'must not run per-artifact ticket_title getState queries',
  )
  assert.ok(
    curatedMetrics.titleQueries <= 2,
    `expected batched title queries <= 2, got ${curatedMetrics.titleQueries}`,
  )
  assert.ok(
    curatedMetrics.reportRowsLoaded <= 40,
    `expected only enrichment reports loaded (<= 40 of 1000), got ${curatedMetrics.reportRowsLoaded}`,
  )
  assert.equal(curatedMetrics.artifactRowsLoaded, 20, 'must push LIMIT into plan_artifact query')

  // 3. deliverables({ curated: false, limit: 10 })
  const uncuratedMetrics = instrumentDb(db, () => deliverables(ctx, { curated: false, limit: 10 }))
  assert.equal(uncuratedMetrics.result.length, 10)
  assert.ok(uncuratedMetrics.result.every((d) => !d.curated))
  assert.equal(uncuratedMetrics.singleTitleGets, 0)
  assert.equal(
    uncuratedMetrics.fullArtifactSelects,
    0,
    'curated: false must not load full plan_artifact rows',
  )
  assert.ok(
    uncuratedMetrics.reportRowsLoaded < 200,
    `expected bounded report rows loaded (< 200 of 1000), got ${uncuratedMetrics.reportRowsLoaded}`,
  )

  // 4. Empty initiator short-circuits with 0 SQLite queries
  const emptyInitMetrics = instrumentDb(db, () => deliverables(ctx, { initiator: '   ' }))
  assert.deepEqual(emptyInitMetrics.result, [])
  assert.equal(emptyInitMetrics.totalQueries, 0)

  // 5. getPlanDetail / collectPlanExecutionArtifacts also batches ticket_title lookups
  const planDetailMetrics = instrumentDb(db, () => getPlanDetail(ctx, targetPlanId))
  assert.ok(planDetailMetrics.result)
  assert.equal(
    planDetailMetrics.singleTitleGets,
    0,
    'getPlanDetail must not run per-artifact ticket_title getState queries',
  )
})

test('Bounded deliverables batches extract incrementally with linear ticket_title lookups and exact unbounded parity', (t) => {
  const ticketCount = 600
  const curatedCount = 60
  const { db } = seedScalableDeliverablesDb(ticketCount, curatedCount)
  t.after(() => db.close())
  const ctx = { db, now: () => 1_800_000_000_000 }

  // Multi-batch selective scan with 0 matches must query each ticket_title:* key at most once.
  const noMatchAll = instrumentDb(db, () =>
    deliverables(ctx, { limit: 20, query: 'no-such-match' }),
  )
  assert.deepEqual(noMatchAll.result, [])
  assert.equal(noMatchAll.singleTitleGets, 0)
  assert.ok(
    noMatchAll.titleKeysQueried <= ticketCount + curatedCount,
    `expected linear ticket_title key lookups (<= ${ticketCount + curatedCount}), got ${noMatchAll.titleKeysQueried}`,
  )

  const noMatchUncurated = instrumentDb(db, () =>
    deliverables(ctx, { limit: 20, curated: false, query: 'no-such-match' }),
  )
  assert.deepEqual(noMatchUncurated.result, [])
  assert.equal(noMatchUncurated.singleTitleGets, 0)
  assert.ok(
    noMatchUncurated.titleKeysQueried <= ticketCount,
    `expected linear ticket_title key lookups (<= ${ticketCount}), got ${noMatchUncurated.titleKeysQueried}`,
  )

  // Verify exact output equivalence between bounded and unbounded queries across multi-batch selective filters.
  const selectiveFilters: DeliverableFilter[] = [
    { query: 'no-such-match', limit: 20 },
    { query: 'Deliverable 5-', limit: 20 },
    { role: 'coder', project: 'project-1', limit: 20 },
    { kind: 'report', curated: false, limit: 20 },
    { kind: 'document', limit: 15 },
    { initiator: 'alice', query: 'Deliverable 10-', limit: 5 },
    { curated: false, role: 'writer', limit: 25 },
  ]
  for (const fc of selectiveFilters) {
    const bounded = deliverables(ctx, fc)
    const unbounded = deliverables(ctx, { ...fc, limit: undefined }).slice(0, fc.limit)
    assert.deepEqual(
      bounded,
      unbounded,
      `bounded vs unbounded mismatch for filter ${JSON.stringify(fc)}`,
    )
  }
})

test('Bounded incremental deliverables preserves PR hydration transitions, curatedByReportId precedence, and shared curated PRs', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  let now = 1_700_000_000_000
  const planId = Number(
    db
      .prepare(
        `INSERT INTO plan (session_id, slug, title, summary, body_markdown, status, project_id, project_name, initiator, created_at, updated_at)
         VALUES ('sess-edge', 'plan-edge', 'Plan Edge', 'sum', 'body', 2, 'proj_e', 'edge', 'alice', ?, ?)`,
      )
      .run(now, now).lastInsertRowid,
  )

  const addTicket = (id: string, title: string) => {
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at, plan_id)
       VALUES (?, ?, '{}', '[]', '{}', ?, ?, ?)`,
    ).run(
      id,
      id.toLowerCase(),
      JSON.stringify({ role: 'coder', projectId: 'proj_e', project: 'edge', initiator: 'alice' }),
      now,
      planId,
    )
    setState(db, `ticket_title:${id}`, title)
  }

  const addReport = (
    ticketId: string,
    suffix: string,
    data: Record<string, unknown>,
    at: number,
  ) => {
    const assignmentId = `A-${ticketId}-${suffix}`
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES (?, ?, 'work', 'done', '', ?)`,
    ).run(assignmentId, ticketId, at)
    return insertReport(db, {
      ticketId,
      assignmentId,
      origin: 'role',
      status: 'ready',
      data: { status: 'ready', summary: 'ok', ...data },
      at,
    })
  }

  // Older report for T-HYDRATE-MERGE establishes PR #303; sibling T-SIBLING also shares PR #303.
  addTicket('T-HYDRATE-MERGE', 'Hydrate Merge Ticket')
  addReport(
    'T-HYDRATE-MERGE',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/303',
      deliverable: { title: 'Old PR 303', body: 'initial', links: ['https://example.com/old-303'] },
    },
    (now += 100),
  )
  addTicket('T-SIBLING-303', 'Sibling 303 Ticket')
  addReport(
    'T-SIBLING-303',
    '1',
    {
      pr: 'https://GITHUB.COM/org/repo/pull/303/files',
      deliverable: {
        title: 'Sibling PR 303',
        body: 'sibling',
        links: ['https://example.com/sib-303'],
      },
      files: ['src/sib-303.ts'],
    },
    (now += 100),
  )

  // Ticket deliverable matching curated A by sourceReportId AND curated B by PR (sourceReportId must win).
  addTicket('T-PREC', 'Precedence Ticket')
  const precReportId = addReport(
    'T-PREC',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/404',
      deliverable: {
        title: 'Prec Deliverable',
        body: 'prec body',
        links: ['https://example.com/prec-link'],
      },
      files: ['src/prec.ts'],
    },
    (now += 100),
  )

  // Filler tickets so bounded batches split older reports from newer reports.
  for (let i = 0; i < 60; i++) {
    const id = `T-EDGE-FILL-${i}`
    addTicket(id, `Edge Fill ${i}`)
    addReport(
      id,
      '1',
      {
        deliverable: { kind: 'document', title: `Fill Doc ${i}`, body: `body ${i}` },
      },
      (now += 10),
    )
  }

  // Newer report for T-HYDRATE-MERGE omits PR; hydration must move it into PR #303 group and merge with T-SIBLING-303.
  addReport(
    'T-HYDRATE-MERGE',
    '2',
    {
      deliverable: {
        title: 'Follow-up Without PR',
        body: 'newer body',
        links: ['https://example.com/new-303'],
      },
    },
    (now += 100),
  )

  // Curated A matched by sourceReportId, Curated B matched by PR #404, Curated C sharing PR #404 with B.
  upsertPlanArtifact(db, {
    planId,
    key: 'curated-by-report',
    kind: 'document',
    title: 'Curated By ReportId',
    body: 'report winner',
    sourceTicketId: 'T-PREC',
    sourceReportId: precReportId,
    role: 'coder',
    at: (now += 100),
  })
  upsertPlanArtifact(db, {
    planId,
    key: 'curated-by-pr-1',
    kind: 'pr',
    title: 'Curated By PR Older',
    pr: 'https://github.com/org/repo/pull/404',
    links: ['https://example.com/curated-pr-1'],
    role: 'coder',
    at: (now += 100),
  })
  upsertPlanArtifact(db, {
    planId,
    key: 'curated-by-pr-2',
    kind: 'pr',
    title: 'Curated By PR Newer',
    pr: 'https://GITHUB.COM/org/repo/pull/404/files',
    links: ['https://example.com/curated-pr-2'],
    role: 'coder',
    at: (now += 100),
  })

  const ctx = { db, now: () => now }
  const cases: DeliverableFilter[] = [
    { limit: 5 },
    { limit: 10 },
    { kind: 'pr', limit: 3 },
    { query: 'src/sib-303.ts', limit: 5 },
    { query: 'prec-link', limit: 5 },
    { curated: false, limit: 5 },
  ]
  for (const fc of cases) {
    const bounded = deliverables(ctx, fc)
    const unbounded = deliverables(ctx, { ...fc, limit: undefined }).slice(0, fc.limit)
    assert.deepEqual(bounded, unbounded, `edge-case mismatch for ${JSON.stringify(fc)}`)
  }

  // Explicitly assert curatedByReportId precedence over curatedByPr.
  const top = deliverables(ctx, { limit: 10 })
  const byReport = top.find((d) => d.title === 'Curated By ReportId')!
  const byPr = top.find((d) => d.title === 'Curated By PR Newer')!
  assert.ok(byReport)
  assert.ok(byPr)
  assert.ok(byReport.links.includes('https://example.com/prec-link'))
  assert.deepEqual(byReport.files, ['src/prec.ts'])
  assert.ok(!byPr.links.includes('https://example.com/prec-link'))
  assert.deepEqual(byPr.links.sort(), [
    'https://example.com/curated-pr-1',
    'https://example.com/curated-pr-2',
  ])

  // Explicitly assert hydrated T-HYDRATE-MERGE merged with T-SIBLING-303.
  const hydratedPr = top.find((d) => d.ticketId === 'T-HYDRATE-MERGE')!
  assert.ok(hydratedPr)
  assert.equal(hydratedPr.pr, 'https://github.com/org/repo/pull/303')
  assert.deepEqual(hydratedPr.files, ['src/sib-303.ts'])
  assert.deepEqual(hydratedPr.links.sort(), [
    'https://example.com/new-303',
    'https://example.com/sib-303',
  ])
})

test('Bounded incremental deliverables handles cross-batch longLived duplicate contentKey, hydration target switch, and curated:false refill', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  let now = 1_700_000_000_000
  const planId = Number(
    db
      .prepare(
        `INSERT INTO plan (session_id, slug, title, summary, body_markdown, status, project_id, project_name, initiator, created_at, updated_at)
         VALUES ('sess-bound', 'plan-bound', 'Plan Bound', 'sum', 'body', 2, 'proj_b', 'bound', 'alice', ?, ?)`,
      )
      .run(now, now).lastInsertRowid,
  )

  const addTicket = (id: string, title: string, opts?: { longLived?: boolean }) => {
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at, plan_id)
       VALUES (?, ?, '{}', '[]', ?, ?, ?, ?)`,
    ).run(
      id,
      id.toLowerCase(),
      JSON.stringify(opts?.longLived ? { longLived: true } : {}),
      JSON.stringify({ role: 'coder', projectId: 'proj_b', project: 'bound', initiator: 'alice' }),
      now,
      planId,
    )
    setState(db, `ticket_title:${id}`, title)
  }

  const addReport = (
    ticketId: string,
    suffix: string,
    data: Record<string, unknown>,
    at: number,
  ) => {
    const assignmentId = `A-${ticketId}-${suffix}`
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES (?, ?, 'work', 'done', '', ?)`,
    ).run(assignmentId, ticketId, at)
    return insertReport(db, {
      ticketId,
      assignmentId,
      origin: 'role',
      status: 'ready',
      data: { status: 'ready', summary: 'ok', ...data },
      at,
    })
  }

  // --- Scenario 1 (older batch): longLived ticket with duplicate non-PR contentKey + distinct non-PR item ---
  addTicket('T-LL-DUP', 'Long Lived Dup', { longLived: true })
  const llDupOldReportId = addReport(
    'T-LL-DUP',
    '1',
    {
      deliverable: { kind: 'document', title: 'Weekly Digest', body: 'identical digest body' },
    },
    (now += 10),
  )
  addReport(
    'T-LL-DUP',
    '2',
    {
      deliverable: { kind: 'document', title: 'Distinct Digest', body: 'unique digest body' },
    },
    (now += 10),
  )

  // --- Scenario 2 (older batch): earlier PR #777 report on T-SWITCH-NEW (will be hydrated later) ---
  addTicket('T-SWITCH-NEW', 'Switch Target Newer')
  addReport(
    'T-SWITCH-NEW',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/777',
      deliverable: { title: 'Switch Initial PR 777', body: 'initial' },
    },
    (now += 10),
  )

  // --- Scenario 3 (older batch): earlier PR #909 reports + truly uncurated fallback tickets ---
  for (let i = 1; i <= 3; i++) {
    addTicket(`T-EX-REAL-${i}`, `Uncurated Real ${i}`)
    addReport(
      `T-EX-REAL-${i}`,
      '1',
      {
        deliverable: {
          kind: 'document',
          title: `ex-target real ${i}`,
          body: `real uncurated body ${i}`,
        },
      },
      (now += 10),
    )
  }
  for (let i = 1; i <= 3; i++) {
    addTicket(`T-EX-DISQ-${i}`, `Disqualified By Hydration ${i}`)
    addReport(
      `T-EX-DISQ-${i}`,
      '1',
      {
        pr: 'https://github.com/org/repo/pull/909',
        deliverable: { title: `Initial PR 909 #${i}`, body: 'establishes curated PR' },
      },
      (now += 10),
    )
  }

  // Filler tickets so Batch 1 (limit=40) strictly separates newer reports from older reports above.
  for (let i = 0; i < 45; i++) {
    const id = `T-BOUND-FILL-${i}`
    addTicket(id, `Bound Fill ${i}`)
    addReport(
      id,
      '1',
      {
        deliverable: { kind: 'document', title: `Filler Doc ${i}`, body: `filler body ${i}` },
      },
      (now += 10),
    )
  }

  // --- Scenario 1 (Batch 1): newer duplicate non-PR contentKey on T-LL-DUP ---
  const llDupNewReportId = addReport(
    'T-LL-DUP',
    '3',
    {
      deliverable: { kind: 'document', title: 'Weekly Digest', body: 'identical digest body' },
    },
    (now += 100),
  )

  // --- Scenario 2 (Batch 1): T-SWITCH-OLD initially binds pr:#777 to curatedByPr;
  // hydration of T-SWITCH-NEW promotes pr:#777's top reportId to switchReportId (curatedByReportId),
  // switching prevTarget !== targetIdx on itemKey 'pr:https://github.com/org/repo/pull/777'.
  addTicket('T-SWITCH-OLD', 'Switch Target Older')
  addReport(
    'T-SWITCH-OLD',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/777',
      deliverable: {
        title: 'Switch Old PR 777',
        body: 'old pr body',
        links: ['https://example.com/switch-old'],
      },
      files: ['src/switch-old.ts'],
    },
    (now += 100),
  )
  const switchReportId = addReport(
    'T-SWITCH-NEW',
    '2',
    {
      deliverable: {
        title: 'Switch New Follow-up',
        body: 'new follow-up without pr',
        links: ['https://example.com/switch-new'],
      },
      files: ['src/switch-new.ts'],
    },
    (now += 100),
  )

  // Curated artifact A matches by PR #777; Curated artifact B matches by sourceReportId = switchReportId.
  upsertPlanArtifact(db, {
    planId,
    key: 'switch-curated-by-pr',
    kind: 'pr',
    title: 'Switch Curated By PR',
    pr: 'https://github.com/org/repo/pull/777',
    links: ['https://example.com/curated-777-pr'],
    role: 'coder',
    at: (now += 100),
  })
  upsertPlanArtifact(db, {
    planId,
    key: 'switch-curated-by-report',
    kind: 'document',
    title: 'Switch Curated By ReportId',
    body: 'report id winner after hydration',
    sourceReportId: switchReportId,
    role: 'coder',
    at: (now += 100),
  })

  // --- Scenario 3 (Batch 1): 3 newer reports matching query 'ex-target' without PR.
  // Early-exit hydration for curated:false discovers their older PR #909 (which is curated),
  // disqualifying all 3 and forcing bounded batching to fetch the next batch for T-EX-REAL-1..3.
  upsertPlanArtifact(db, {
    planId,
    key: 'curated-pr-909',
    kind: 'pr',
    title: 'Curated PR 909',
    pr: 'https://github.com/org/repo/pull/909',
    role: 'coder',
    at: (now += 100),
  })
  for (let i = 1; i <= 3; i++) {
    addReport(
      `T-EX-DISQ-${i}`,
      '2',
      {
        deliverable: {
          kind: 'document',
          title: `ex-target disq ${i}`,
          body: `will inherit curated pr 909 #${i}`,
        },
      },
      (now += 100),
    )
  }

  const ctx = { db, now: () => now }

  // 1. Cross-batch longLived duplicate non-PR contentKey: keeps newer Weekly Digest + Distinct Digest, drops older duplicate.
  const llBounded = deliverables(ctx, { query: 'Digest', limit: 5 })
  const llUnbounded = deliverables(ctx, { query: 'Digest' }).slice(0, 5)
  assert.deepEqual(llBounded, llUnbounded)
  assert.equal(llBounded.length, 2)
  assert.equal(llBounded[0].title, 'Weekly Digest')
  assert.equal(llBounded[0].reportId, llDupNewReportId)
  assert.notEqual(llBounded[0].reportId, llDupOldReportId)
  assert.equal(llBounded[1].title, 'Distinct Digest')

  // 2. Out-of-order hydration switching prevTarget !== targetIdx on pr:#777:
  // Switch Curated By ReportId gets merged files/links from both T-SWITCH-NEW and T-SWITCH-OLD,
  // while Switch Curated By PR does NOT retain stale files/links from T-SWITCH-OLD.
  const switchBounded = deliverables(ctx, { limit: 10 })
  const switchUnbounded = deliverables(ctx).slice(0, 10)
  assert.deepEqual(switchBounded, switchUnbounded)
  const byReport = switchBounded.find((d) => d.title === 'Switch Curated By ReportId')!
  const byPr = switchBounded.find((d) => d.title === 'Switch Curated By PR')!
  assert.ok(byReport)
  assert.ok(byPr)
  assert.deepEqual(byReport.files?.sort(), ['src/switch-new.ts', 'src/switch-old.ts'])
  assert.deepEqual(byReport.links.sort(), [
    'https://example.com/switch-new',
    'https://example.com/switch-old',
  ])
  assert.equal(byPr.files, undefined)
  assert.deepEqual(byPr.links, ['https://example.com/curated-777-pr'])

  // 3. curated: false early-exit hydration disqualifies T-EX-DISQ-1..3 and fetches next batch for T-EX-REAL-1..3.
  const exBounded = deliverables(ctx, { curated: false, query: 'ex-target', limit: 3 })
  const exUnbounded = deliverables(ctx, { curated: false, query: 'ex-target' }).slice(0, 3)
  assert.deepEqual(exBounded, exUnbounded)
  assert.deepEqual(
    exBounded.map((d) => d.ticketId),
    ['T-EX-REAL-3', 'T-EX-REAL-2', 'T-EX-REAL-1'],
  )
})
