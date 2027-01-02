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
  handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>
  constructor(handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>) {
    this.handler = handler
  }
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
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
  let nextHandler: ((engine: RoleEngine, card: RoleCard) => void | Promise<void>) | undefined
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (nextHandler) {
      await nextHandler(engine, card)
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
        await engine.report(card.ticketId, card.role, outcome.report)
        return
      }
    }
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'default' })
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
  nextHandler = async (engine, card) => {
    if (card.kind !== 'dispatch') return
    await engine.report(card.ticketId, card.role, {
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

test('Deliverables summary mode (includeBody: false) omits body, sets hasBody, uses bounded batches, and reportId fetches full body with initiator auth', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-deliv-summary-'))
  const db = openStore(join(dir, 'hub.db'))
  let now = 500_000

  const planAlice = Number(
    db
      .prepare(
        `INSERT INTO plan (slug, title, status, project_name, project_id, initiator, created_at, updated_at)
         VALUES (?, ?, 'executing', ?, ?, ?, ?, ?)`,
      )
      .run('alice-plan', 'Alice Plan', 'alpha', 'proj_alpha', 'alice', now, now).lastInsertRowid,
  )
  const planBob = Number(
    db
      .prepare(
        `INSERT INTO plan (slug, title, status, project_name, project_id, initiator, created_at, updated_at)
         VALUES (?, ?, 'executing', ?, ?, ?, ?, ?)`,
      )
      .run('bob-plan', 'Bob Plan', 'beta', 'proj_beta', 'bob', now, now).lastInsertRowid,
  )

  const seedTicketReport = (
    ticketId: string,
    initiator: string,
    planId: number | null,
    report: Record<string, unknown>,
    at: number,
  ): number => {
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at, plan_id)
       VALUES (?, ?, '{}', '[]', '{}', ?, ?, ?)`,
    ).run(
      ticketId,
      ticketId.toLowerCase(),
      JSON.stringify({
        initiator,
        role: 'coder',
        project: initiator === 'alice' ? 'alpha' : 'beta',
      }),
      at,
      planId,
    )
    const assignmentId = `A-${ticketId}`
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES (?, ?, 'work', 'done', '', ?)`,
    ).run(assignmentId, ticketId, at)
    return insertReport(db, {
      ticketId,
      assignmentId,
      status: 'ready',
      origin: 'role',
      data: { status: 'ready', summary: 'ok', ...report },
      at: at + 2,
    })
  }

  // Seed 250 older alice reports with large 4KB bodies + 1 bodyless PR report + 1 newest body report + 1 bob report.
  const largeBody = `# Big Report\n\n${'x'.repeat(4096)}`
  db.exec('BEGIN')
  for (let i = 0; i < 250; i++) {
    seedTicketReport(
      `T-OLD-${i}`,
      'alice',
      null,
      { deliverable: { kind: 'document', title: `Old Doc ${i}`, body: largeBody } },
      (now += 10),
    )
  }
  db.exec('COMMIT')

  const prOnlyReportId = seedTicketReport(
    'T-PR-ONLY',
    'alice',
    planAlice,
    { pr: 'https://github.com/org/repo/pull/777', deliverable: { kind: 'pr', title: 'PR Only' } },
    (now += 10),
  )
  const newestAliceReportId = seedTicketReport(
    'T-ALICE-NEW',
    'alice',
    planAlice,
    {
      deliverable: {
        kind: 'report',
        title: 'Alice Final Report',
        body: 'Alice full markdown body',
      },
    },
    (now += 10),
  )
  const bobReportId = seedTicketReport(
    'T-BOB-1',
    'bob',
    planBob,
    { deliverable: { kind: 'report', title: 'Bob Secret Report', body: 'Bob confidential body' } },
    (now += 10),
  )

  const aliceCurated = upsertPlanArtifact(db, {
    planId: planAlice,
    key: 'alice-spec',
    kind: 'document',
    title: 'Alice Curated Spec',
    body: 'Alice curated markdown body',
    role: 'writer',
    at: (now += 10),
  })
  const aliceCuratedReportId = -(1_000_000 + aliceCurated.id)

  const bobCurated = upsertPlanArtifact(db, {
    planId: planBob,
    key: 'bob-spec',
    kind: 'document',
    title: 'Bob Curated Spec',
    body: 'Bob curated markdown body',
    role: 'writer',
    at: (now += 10),
  })
  const bobCuratedReportId = -(1_000_000 + bobCurated.id)

  // Instrument DB prepare to prove bounded batches are used when limit is passed with includeBody: false.
  let reportQueryCount = 0
  let totalReportRowsFetched = 0
  const origPrepare = db.prepare.bind(db)
  ;(db as unknown as { prepare: typeof db.prepare }).prepare = ((sql: string) => {
    const stmt = origPrepare(sql)
    if (sql.includes('FROM report r')) {
      const origAll = stmt.all.bind(stmt)
      ;(stmt as unknown as { all: typeof stmt.all }).all = (...args: unknown[]) => {
        reportQueryCount++
        const rows = origAll(...(args as Parameters<typeof origAll>))
        totalReportRowsFetched += rows.length
        return rows
      }
    }
    return stmt
  }) as typeof db.prepare

  const ctx = { db, now: () => now }
  const summaries = deliverables(ctx, { limit: 10, includeBody: false })
  assert.equal(summaries.length, 10)
  assert.ok(reportQueryCount >= 1)
  assert.ok(
    totalReportRowsFetched < 150,
    `expected bounded batch path to fetch <150 rows, got ${totalReportRowsFetched}`,
  )

  // Every summary item must omit body and carry accurate hasBody.
  for (const item of summaries) {
    assert.equal('body' in item, false, `expected body omitted for ${item.reportId}`)
    assert.equal(typeof item.hasBody, 'boolean')
  }
  const prSummary = summaries.find((d) => d.reportId === prOnlyReportId)!
  assert.ok(prSummary)
  assert.equal(prSummary.hasBody, false)
  const aliceSummary = summaries.find((d) => d.reportId === newestAliceReportId)!
  assert.ok(aliceSummary)
  assert.equal(aliceSummary.hasBody, true)
  const curatedSummary = summaries.find((d) => d.reportId === aliceCuratedReportId)!
  assert.ok(curatedSummary)
  assert.equal(curatedSummary.hasBody, true)
  assert.equal('body' in curatedSummary, false)

  // reportId + includeBody: true returns full body for both positive ticket report ID and negative curated ID.
  const fullTicket = deliverables(ctx, {
    reportId: newestAliceReportId,
    includeBody: true,
    limit: 1,
  })
  assert.equal(fullTicket.length, 1)
  assert.equal(fullTicket[0].reportId, newestAliceReportId)
  assert.equal(fullTicket[0].body, 'Alice full markdown body')
  assert.equal(fullTicket[0].hasBody, true)

  const fullCurated = deliverables(ctx, {
    reportId: aliceCuratedReportId,
    includeBody: true,
    limit: 1,
  })
  assert.equal(fullCurated.length, 1)
  assert.equal(fullCurated[0].reportId, aliceCuratedReportId)
  assert.equal(fullCurated[0].body, 'Alice curated markdown body')
  assert.equal(fullCurated[0].hasBody, true)

  // Initiator authorization is strictly enforced for both positive and negative reportId lookups.
  assert.equal(
    deliverables(ctx, { reportId: newestAliceReportId, initiator: 'alice', includeBody: true })
      .length,
    1,
  )
  assert.deepEqual(
    deliverables(ctx, { reportId: newestAliceReportId, initiator: 'bob', includeBody: true }),
    [],
  )
  assert.deepEqual(
    deliverables(ctx, { reportId: bobReportId, initiator: 'alice', includeBody: true }),
    [],
  )
  assert.equal(
    deliverables(ctx, { reportId: aliceCuratedReportId, initiator: 'alice', includeBody: true })
      .length,
    1,
  )
  assert.deepEqual(
    deliverables(ctx, { reportId: aliceCuratedReportId, initiator: 'bob', includeBody: true }),
    [],
  )
  assert.deepEqual(
    deliverables(ctx, { reportId: bobCuratedReportId, initiator: 'alice', includeBody: true }),
    [],
  )

  // Verify HTTP API route parses includeBody & reportId, enforces user scoping, and rejects invalid values.
  const apiHandlers = createClientApi({
    users: {
      authenticate: (token: string) => {
        if (token === 'admin-tok') return { login: 'admin', admin: true, scope: 'full' }
        if (token === 'alice-tok') return { login: 'alice', admin: false, scope: 'full' }
        if (token === 'bob-tok') return { login: 'bob', admin: false, scope: 'full' }
        return null
      },
    },
    inspect: {
      deliverables: (filter) => deliverables(ctx, filter),
    } as Parameters<typeof createClientApi>[0]['inspect'],
  } as Parameters<typeof createClientApi>[0])
  const server = createServer((req, res) => apiHandlers.clientApi(req, res))
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  const port = (server.address() as AddressInfo).port
  try {
    const post = async (token: string, body: Record<string, unknown>) => {
      const res = await fetch(`http://127.0.0.1:${port}/api/v1/deliverables`, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify(body),
      })
      return { status: res.status, data: (await res.json()) as Record<string, unknown> }
    }

    const summaryRes = await post('alice-tok', { limit: 10, includeBody: false })
    assert.equal(summaryRes.status, 200)
    const aliceItems = summaryRes.data.deliverables as DeliverableView[]
    assert.ok(aliceItems.length > 0)
    assert.ok(aliceItems.every((d) => !('body' in d) && typeof d.hasBody === 'boolean'))
    assert.ok(
      !aliceItems.some((d) => d.reportId === bobReportId || d.reportId === bobCuratedReportId),
    )

    const detailRes = await post('alice-tok', {
      reportId: aliceCuratedReportId,
      includeBody: true,
      limit: 1,
    })
    assert.equal(detailRes.status, 200)
    assert.equal(
      (detailRes.data.deliverables as DeliverableView[])[0]?.body,
      'Alice curated markdown body',
    )

    const forbiddenBob = await post('bob-tok', {
      reportId: newestAliceReportId,
      includeBody: true,
      limit: 1,
    })
    assert.equal(forbiddenBob.status, 200)
    assert.deepEqual(forbiddenBob.data.deliverables, [])

    const badIncludeBody = await post('admin-tok', { includeBody: 'yes' })
    assert.equal(badIncludeBody.status, 400)
    const badReportId = await post('admin-tok', { reportId: 0 })
    assert.equal(badReportId.status, 400)
    const badBoolReportId = await post('admin-tok', { reportId: true })
    assert.equal(badBoolReportId.status, 400)
    const badArrayReportId = await post('admin-tok', { reportId: [1] })
    assert.equal(badArrayReportId.status, 400)
    const badUnsafeReportId = await post('admin-tok', { reportId: Number.MAX_SAFE_INTEGER + 1 })
    assert.equal(badUnsafeReportId.status, 400)
  } finally {
    server.closeAllConnections()
    await new Promise<void>((resolve) => server.close(() => resolve()))
    db.close()
  }
})

test('Deliverables includeBody: false preserves non-PR deduplication, query body search, and reportId PR-sibling/curated parity', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  const now = 1_750_000_000_000
  const ctx = { db, now: () => now + 10_000 }

  // 1. Long-lived ticket with two non-PR deliverables sharing identical empty title/links/files but distinct bodies.
  db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
     VALUES ('T-LL', 't-ll', '{}', '[]', ?, ?, ?)`,
  ).run(JSON.stringify({ longLived: true }), JSON.stringify({ initiator: 'alice' }), now)
  db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES ('A-LL-1', 'T-LL', 'work', 'done', '', ?), ('A-LL-2', 'T-LL', 'work', 'done', '', ?)`,
  ).run(now + 1, now + 2)
  const llRep1 = insertReport(db, {
    ticketId: 'T-LL',
    assignmentId: 'A-LL-1',
    origin: 'worker',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'ok',
      deliverable: { kind: 'report', body: 'First distinct body with needle-alpha-token' },
    },
    at: now + 10,
  })
  const llRep2 = insertReport(db, {
    ticketId: 'T-LL',
    assignmentId: 'A-LL-2',
    origin: 'worker',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'ok',
      deliverable: { kind: 'report', body: 'Second distinct body with needle-beta-token' },
    },
    at: now + 20,
  })

  const fullLl = deliverables(ctx, { ticketId: 'T-LL', includeBody: true })
  const summaryLl = deliverables(ctx, { ticketId: 'T-LL', includeBody: false })
  const boundedSummaryLl = deliverables(ctx, { limit: 10, includeBody: false }).filter(
    (d) => d.ticketId === 'T-LL',
  )
  assert.deepEqual(
    fullLl.map((d) => d.reportId),
    [llRep2, llRep1],
  )
  assert.deepEqual(
    summaryLl.map((d) => d.reportId),
    [llRep2, llRep1],
    'includeBody: false must not collapse distinct-body non-PR deliverables',
  )
  assert.deepEqual(
    boundedSummaryLl.map((d) => d.reportId),
    [llRep2, llRep1],
    'bounded includeBody: false must not collapse distinct-body non-PR deliverables',
  )
  for (const item of [...summaryLl, ...boundedSummaryLl]) {
    assert.equal('body' in item, false)
    assert.equal(item.hasBody, true)
  }

  // 2. Backend query search matches body text even when includeBody is false (both unbounded and bounded).
  const queryUnbounded = deliverables(ctx, { query: 'needle-alpha-token', includeBody: false })
  const queryBounded = deliverables(ctx, {
    query: 'needle-alpha-token',
    limit: 10,
    includeBody: false,
  })
  assert.equal(queryUnbounded.length, 1)
  assert.equal(queryUnbounded[0].reportId, llRep1)
  assert.equal('body' in queryUnbounded[0], false)
  assert.equal(queryUnbounded[0].hasBody, true)
  assert.deepEqual(queryBounded, queryUnbounded)

  // 3. Positive reportId PR-sibling hydration parity:
  //    Ticket T-PR-A has the newer report carrying only the PR (no body).
  //    Sibling ticket T-PR-B has an earlier worker report carrying the same PR AND a newer Role final report carrying body (without repeating pr).
  const sharedPr = 'https://github.com/org/repo/pull/777'
  db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
     VALUES ('T-PR-A', 't-pr-a', '{}', '[]', '{}', ?, ?),
            ('T-PR-B', 't-pr-b', '{}', '[]', '{}', ?, ?)`,
  ).run(
    JSON.stringify({ initiator: 'alice', role: 'coder' }),
    now + 30,
    JSON.stringify({ initiator: 'alice', role: 'coder' }),
    now + 31,
  )
  db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES ('A-PR-A', 'T-PR-A', 'coder', 'done', '', ?),
            ('A-PR-B-W', 'T-PR-B', 'work', 'done', '', ?),
            ('A-PR-B-R', 'T-PR-B', 'coder', 'done', '', ?)`,
  ).run(now + 40, now + 32, now + 35)
  insertReport(db, {
    ticketId: 'T-PR-B',
    assignmentId: 'A-PR-B-W',
    origin: 'role',
    status: 'ready',
    data: { status: 'ready', summary: 'opened pr', pr: sharedPr },
    at: now + 33,
  })
  insertReport(db, {
    ticketId: 'T-PR-B',
    assignmentId: 'A-PR-B-R',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'role final',
      deliverable: { kind: 'report', title: 'Sibling Role Body', body: 'Hydrated sibling body!' },
    },
    at: now + 36,
  })
  const prAReportId = insertReport(db, {
    ticketId: 'T-PR-A',
    assignmentId: 'A-PR-A',
    origin: 'role',
    status: 'ready',
    data: { status: 'ready', summary: 'latest pr touch', pr: sharedPr },
    at: now + 50,
  })

  const prFromList = deliverables(ctx, { limit: 20, includeBody: false }).find(
    (d) => d.reportId === prAReportId,
  )
  assert.ok(prFromList)
  assert.equal(prFromList.hasBody, true)

  const prByReportId = deliverables(ctx, {
    reportId: prAReportId,
    includeBody: true,
    limit: 1,
  })
  assert.equal(prByReportId.length, 1)
  assert.equal(prByReportId[0].reportId, prAReportId)
  assert.equal(prByReportId[0].body, 'Hydrated sibling body!')
  assert.equal(prByReportId[0].hasBody, true)

  // 4. Negative reportId merges body/links from sibling curated plan_artifact rows sharing the same PR,
  //    and positive reportId with curated: false is excluded when shadowed by a plan_artifact.
  const planId = Number(
    db
      .prepare(
        `INSERT INTO plan (session_id, slug, title, summary, body_markdown, status, initiator, created_at, updated_at)
         VALUES ('sess-parity', 'plan-parity', 'Parity Plan', 'sum', 'body', 2, 'alice', ?, ?)`,
      )
      .run(now + 60, now + 60).lastInsertRowid,
  )
  const curatedPr = 'https://github.com/org/repo/pull/888'
  db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at, plan_id)
     VALUES ('T-SHAD', 't-shad', '{}', '[]', '{}', ?, ?, ?)`,
  ).run(JSON.stringify({ initiator: 'alice' }), now + 61, planId)
  db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES ('A-SHAD', 'T-SHAD', 'work', 'done', '', ?)`,
  ).run(now + 62)
  const shadowedReportId = insertReport(db, {
    ticketId: 'T-SHAD',
    assignmentId: 'A-SHAD',
    origin: 'worker',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'shadowed',
      pr: curatedPr,
      deliverable: { kind: 'pr', title: 'Shadowed PR', body: 'Raw ticket body' },
    },
    at: now + 63,
  })
  const olderCurated = upsertPlanArtifact(db, {
    planId,
    key: 'older-pr-artifact',
    kind: 'pr',
    title: 'Older Curated PR',
    body: 'Body from older curated sibling',
    pr: curatedPr,
    links: ['https://example.com/older-link'],
    at: now + 70,
  })
  const newerCurated = upsertPlanArtifact(db, {
    planId,
    key: 'newer-pr-artifact',
    kind: 'pr',
    title: 'Newer Curated PR',
    body: null,
    pr: curatedPr,
    links: ['https://example.com/newer-link'],
    sourceReportId: shadowedReportId,
    at: now + 80,
  })
  const newerCuratedReportId = -(1_000_000 + newerCurated.id)
  assert.notEqual(olderCurated.id, newerCurated.id)

  const curatedById = deliverables(ctx, {
    reportId: newerCuratedReportId,
    includeBody: true,
    limit: 1,
  })
  assert.equal(curatedById.length, 1)
  assert.equal(curatedById[0].reportId, newerCuratedReportId)
  assert.equal(curatedById[0].body, 'Body from older curated sibling')
  assert.equal(curatedById[0].hasBody, true)
  assert.ok(curatedById[0].links.includes('https://example.com/older-link'))
  assert.ok(curatedById[0].links.includes('https://example.com/newer-link'))

  // Positive reportId shadowed by plan_artifact must return [] when curated: false.
  assert.deepEqual(
    deliverables(ctx, { reportId: shadowedReportId, curated: false, includeBody: true }),
    [],
  )
})

test('Pre-filtered bounded deliverables matches unfiltered-then-filtered parity across project, role, kind, query, curated enrichment, multi-report batches, and cross-ticket PR merges', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  const projects: ProjectConfig[] = Array.from({ length: 30 }, (_, i) => ({
    id: `proj_${i}`,
    name: `project-${i}`,
    kind: 'local',
    path: `/tmp/project-${i}`,
  }))
  const roles = ['coder', 'writer', 'reviewer', 'analyst', 'planner']
  let now = 1_700_000_000_000

  const plan29 = Number(
    db
      .prepare(
        `INSERT INTO plan (session_id, slug, title, summary, body_markdown, status, project_id, project_name, initiator, created_at, updated_at)
         VALUES ('sess-p29', 'plan-p29', 'Plan 29', 'sum', 'body', 2, 'proj_29', 'project-29', 'alice', ?, ?)`,
      )
      .run(now, now).lastInsertRowid,
  )
  const planNoProj = Number(
    db
      .prepare(
        `INSERT INTO plan (session_id, slug, title, summary, body_markdown, status, project_id, project_name, initiator, created_at, updated_at)
         VALUES ('sess-noproj', 'plan-noproj', 'Plan NoProj', 'sum', 'body', 2, NULL, NULL, 'alice', ?, ?)`,
      )
      .run(now, now).lastInsertRowid,
  )

  const addTicket = (opts: {
    id: string
    title: string
    role?: string
    projectId?: string
    project?: string
    planId?: number
    longLived?: boolean
  }) => {
    const placement: Record<string, unknown> = { initiator: 'alice' }
    if (opts.role) placement.role = opts.role
    if (opts.projectId) placement.projectId = opts.projectId
    if (opts.project) placement.project = opts.project
    const mandate = opts.longLived ? JSON.stringify({ longLived: true }) : '{}'
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at, plan_id)
       VALUES (?, ?, '{}', '[]', ?, ?, ?, ?)`,
    ).run(
      opts.id,
      opts.id.toLowerCase(),
      mandate,
      JSON.stringify(placement),
      now,
      opts.planId ?? null,
    )
    setState(db, `ticket_title:${opts.id}`, opts.title)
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

  // 1. Cross-ticket PR #701: older disqualified ticket enriches newer qualifying ticket.
  addTicket({
    id: 'T-PR-DISQ-OLD',
    title: 'Disqualified Older PR 701',
    role: 'reviewer',
    projectId: 'proj_0',
    project: 'project-0',
  })
  addReport(
    'T-PR-DISQ-OLD',
    '1',
    {
      pr: 'https://GITHUB.COM/org/repo/pull/701/files',
      deliverable: {
        title: 'Older Sibling 701',
        body: 'older sibling body',
        links: ['https://example.com/disq-old-701'],
      },
      files: ['src/disq-old-701.ts'],
    },
    (now += 100),
  )

  // 2. Cross-ticket PR #702: older qualifying ticket superseded by newer disqualified ticket.
  addTicket({
    id: 'T-PR-QUAL-OLD',
    title: 'Qualifying Older PR 702',
    role: 'planner',
    projectId: 'proj_29',
    project: 'project-29',
  })
  addReport(
    'T-PR-QUAL-OLD',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/702',
      deliverable: { title: 'Qualifying 702', body: 'qualifying 702 body' },
    },
    (now += 100),
  )

  // 3. Cross-ticket PR #703: older qualifying ticket provides fallback project to newer no-project ticket.
  addTicket({
    id: 'T-PR-PROJ-OLD',
    title: 'Fallback Project Provider 703',
    role: 'reviewer',
    projectId: 'proj_29',
    project: 'project-29',
  })
  addReport(
    'T-PR-PROJ-OLD',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/703',
      deliverable: { title: 'Fallback 703 Old', body: 'provides project-29' },
      files: ['src/fallback-703.ts'],
    },
    (now += 100),
  )

  // 4. Disqualified tickets enriching curated artifacts (via sourceReportId, shared PR, and fallback project).
  addTicket({
    id: 'T-CUR-SRC',
    title: 'Curated Source Disqualified',
    role: 'coder',
    projectId: 'proj_0',
    project: 'project-0',
    planId: plan29,
  })
  const curSrcReportId = addReport(
    'T-CUR-SRC',
    '1',
    {
      deliverable: {
        kind: 'document',
        title: 'Raw Source Doc',
        body: 'source body',
        links: ['https://example.com/cur-src-link'],
      },
      files: ['src/cur-src.ts'],
    },
    (now += 100),
  )

  addTicket({
    id: 'T-CUR-PR-SIB',
    title: 'Curated PR Sibling Disqualified',
    role: 'reviewer',
    projectId: 'proj_2',
    project: 'project-2',
  })
  addReport(
    'T-CUR-PR-SIB',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/704',
      deliverable: {
        title: 'Curated PR Sibling',
        body: 'sibling body',
        links: ['https://example.com/cur-pr-sib'],
      },
      files: ['src/cur-pr-sib.ts'],
    },
    (now += 100),
  )

  addTicket({
    id: 'T-CUR-PROJ-SIB',
    title: 'Curated Fallback Project Sibling',
    role: 'reviewer',
    projectId: 'proj_29',
    project: 'project-29',
  })
  addReport(
    'T-CUR-PROJ-SIB',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/705',
      deliverable: { title: 'Curated Fallback PR 705', body: 'provides fallback project' },
    },
    (now += 100),
  )

  // 5. Long-lived ticket in project-29.
  addTicket({
    id: 'T-LONGLIVED-29',
    title: 'Long Lived 29',
    role: 'planner',
    projectId: 'proj_29',
    project: 'project-29',
    longLived: true,
  })
  addReport(
    'T-LONGLIVED-29',
    '1',
    { deliverable: { kind: 'report', title: 'LongLived Run 1', body: 'run 1 body' } },
    (now += 100),
  )

  // 6. Filler tickets with multi-report runs interleaved across batch boundaries.
  const fillerCount = 120
  for (let i = 0; i < fillerCount; i++) {
    const id = `T-FILL-${String(i).padStart(3, '0')}`
    const pIdx = i % 30
    addTicket({
      id,
      title: `Filler Title ${i}`,
      role: roles[i % roles.length],
      projectId: projects[pIdx].id,
      project: projects[pIdx].name,
    })
  }
  for (let r = 0; r < 2; r++) {
    for (let i = 0; i < fillerCount; i++) {
      const id = `T-FILL-${String(i).padStart(3, '0')}`
      addReport(
        id,
        String(r),
        {
          deliverable: {
            kind: (i + r) % 2 === 0 ? 'report' : 'document',
            title: `Filler Deliverable ${i}-${r}`,
            body: `Filler body for ${i} run ${r}`,
            links: [`https://example.com/fill/${i}/${r}`],
          },
          files: [`src/fill-${i}-${r}.ts`],
        },
        (now += 10),
      )
    }
  }

  // Newer reports after filler to ensure cross-batch hydration is exercised.
  addReport(
    'T-LONGLIVED-29',
    '2',
    { deliverable: { kind: 'report', title: 'LongLived Run 2', body: 'run 2 body' } },
    (now += 100),
  )

  addTicket({
    id: 'T-PR-QUAL-NEW',
    title: 'Qualifying Newer PR 701',
    role: 'coder',
    projectId: 'proj_29',
    project: 'project-29',
  })
  addReport(
    'T-PR-QUAL-NEW',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/701',
      deliverable: {
        title: 'Qualifying 701',
        body: 'newer qualifying body',
        links: ['https://example.com/qual-new-701'],
      },
    },
    (now += 100),
  )

  addTicket({
    id: 'T-PR-DISQ-NEW',
    title: 'Disqualified Newer PR 702',
    role: 'reviewer',
    projectId: 'proj_1',
    project: 'project-1',
  })
  addReport(
    'T-PR-DISQ-NEW',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/702',
      deliverable: { title: 'Disqualified Winner 702', body: 'wins over older qualifying 702' },
    },
    (now += 100),
  )

  addTicket({
    id: 'T-PR-NOPROJ-NEW',
    title: 'No Project Newer PR 703',
    role: 'coder',
  })
  addReport(
    'T-PR-NOPROJ-NEW',
    '1',
    {
      pr: 'https://github.com/org/repo/pull/703',
      deliverable: { title: 'NoProj 703 New', body: 'inherits project-29 from older sibling' },
    },
    (now += 100),
  )

  upsertPlanArtifact(db, {
    planId: plan29,
    key: 'curated-from-disq-source',
    kind: 'document',
    title: 'Curated From Disq Source',
    body: 'curated source doc',
    sourceTicketId: 'T-CUR-SRC',
    sourceReportId: curSrcReportId,
    role: 'planner',
    at: (now += 100),
  })
  upsertPlanArtifact(db, {
    planId: plan29,
    key: 'curated-from-disq-pr',
    kind: 'pr',
    title: 'Curated From Disq PR',
    pr: 'https://github.com/org/repo/pull/704',
    role: 'planner',
    at: (now += 100),
  })
  upsertPlanArtifact(db, {
    planId: planNoProj,
    key: 'curated-fallback-proj',
    kind: 'pr',
    title: 'Curated Fallback Proj',
    pr: 'https://github.com/org/repo/pull/705',
    role: 'planner',
    at: (now += 100),
  })

  const ctx = { db, now: () => now + 1000, projects }
  const allUnfiltered = deliverables(ctx)
  const unfilteredThenFiltered = (f: DeliverableFilter): DeliverableView[] => {
    const project = f.project?.trim().toLowerCase()
    const role = f.role?.trim().toLowerCase()
    const kinds =
      f.kind !== undefined ? new Set(Array.isArray(f.kind) ? f.kind : [f.kind]) : undefined
    const query = f.query?.trim().toLowerCase()
    const res = allUnfiltered.filter((d) => {
      if (d.kind === 'handoff') return false
      if (project) {
        const p = d.project?.toLowerCase() ?? ''
        const pid = d.projectId?.toLowerCase() ?? ''
        if (p !== project && pid !== project) return false
      }
      if (role && (d.role?.toLowerCase() ?? '') !== role) return false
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
    return typeof f.limit === 'number' ? res.slice(0, f.limit) : res
  }

  const filterCases: DeliverableFilter[] = [
    { project: 'project-29', limit: 20 },
    { project: 'proj_29', limit: 20 },
    { project: '  PROJECT-29  ', limit: 3 },
    { role: 'planner', limit: 20 },
    { role: 'coder', limit: 5 },
    { project: 'project-29', role: 'planner', limit: 20 },
    { project: 'project-29', role: 'coder', limit: 20 },
    { project: 'project-29', kind: 'report', limit: 20 },
    { project: 'project-29', kind: 'pr', limit: 20 },
    { role: 'coder', kind: ['pr', 'document'], limit: 10 },
    { query: 'src/disq-old-701.ts', limit: 10 },
    { query: 'cur-pr-sib', limit: 10 },
    { query: 'Filler Title 119', limit: 10 },
    { query: 'Filler body', project: 'project-29', limit: 10 },
    { curated: true, project: 'project-29', limit: 10 },
    { curated: false, project: 'project-29', limit: 20 },
    { curated: false, role: 'coder', limit: 10 },
    { curated: false, role: 'planner', limit: 20 },
  ]

  for (const fc of filterCases) {
    assert.deepEqual(
      deliverables(ctx, fc),
      unfilteredThenFiltered(fc),
      `filtered vs unfiltered-then-filtered mismatch for ${JSON.stringify(fc)}`,
    )
  }

  // Also verify planId-scoped filtered parity against unbounded planId scan.
  assert.deepEqual(
    deliverables(ctx, { planId: plan29, role: 'planner', limit: 10 }),
    deliverables(ctx, { planId: plan29, role: 'planner' }).slice(0, 10),
  )

  // Explicit assertions for the tricky cross-ticket PR & curated enrichment cases.
  const proj29 = deliverables(ctx, { project: 'project-29', limit: 20 })
  const pr701 = proj29.find((d) => d.pr === 'https://github.com/org/repo/pull/701')!
  assert.ok(pr701)
  assert.deepEqual(pr701.files, ['src/disq-old-701.ts'])
  assert.deepEqual(pr701.links.sort(), [
    'https://example.com/disq-old-701',
    'https://example.com/qual-new-701',
  ])
  assert.equal(
    proj29.find((d) => d.pr === 'https://github.com/org/repo/pull/702'),
    undefined,
    'newer disqualified ticket must supersede older qualifying ticket on PR #702',
  )
  const pr703 = proj29.find((d) => d.pr === 'https://github.com/org/repo/pull/703')!
  assert.ok(pr703, 'no-project newer ticket must inherit project-29 from older PR sibling')
  assert.equal(pr703.ticketId, 'T-PR-NOPROJ-NEW')
  assert.equal(pr703.project, 'project-29')

  const curSrc = proj29.find((d) => d.title === 'Curated From Disq Source')!
  assert.ok(curSrc)
  assert.deepEqual(curSrc.files, ['src/cur-src.ts'])
  assert.ok(curSrc.links.includes('https://example.com/cur-src-link'))

  const curPr = proj29.find((d) => d.title === 'Curated From Disq PR')!
  assert.ok(curPr)
  assert.deepEqual(curPr.files, ['src/cur-pr-sib.ts'])
  assert.ok(curPr.links.includes('https://example.com/cur-pr-sib'))

  const curFallback = proj29.find((d) => d.title === 'Curated Fallback Proj')!
  assert.ok(curFallback)
  assert.equal(curFallback.project, 'project-29')

  // Single-ticket deliverables(ticketId) remains unchanged.
  const single = deliverables(ctx, 'T-PR-QUAL-NEW')
  assert.equal(single.length, 1)
  assert.equal(single[0].ticketId, 'T-PR-QUAL-NEW')
})

test('Multi-batch sparse project, role, and query scans skip disqualified report parsing and parse each report row at most once', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  const ticketCount = 300
  const reportsPerTicket = 3
  const projects: ProjectConfig[] = Array.from({ length: 30 }, (_, i) => ({
    id: `proj_${i}`,
    name: `project-${i}`,
    kind: 'local',
    path: `/tmp/project-${i}`,
  }))
  const roles = ['coder', 'writer', 'reviewer', 'analyst', 'planner']
  const now = 1_700_000_000_000

  const ticketMeta = new Map<string, { project: string; role: string }>()
  const reportDataToInfo = new Map<string, { rowId: number; ticketId: string }>()

  db.exec('BEGIN')
  const insertTicket = db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
     VALUES (?, ?, '{}', '[]', '{}', ?, ?)`,
  )
  const insertAssign = db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES (?, ?, 'work', 'done', '', ?)`,
  )
  for (let i = 0; i < ticketCount; i++) {
    const ticketId = `T-${String(i).padStart(4, '0')}`
    const project = projects[i % 30]
    const role = roles[i % roles.length]
    ticketMeta.set(ticketId, { project: project.name, role })
    insertTicket.run(
      ticketId,
      `t-${i}`,
      JSON.stringify({
        role,
        projectId: project.id,
        project: project.name,
        initiator: 'alice',
      }),
      now + i,
    )
    setState(db, `ticket_title:${ticketId}`, `Ticket Title ${i}`)
  }

  // Interleave report timestamps so every ticket's 3 reports span multiple bounded batches.
  for (let r = 0; r < reportsPerTicket; r++) {
    for (let i = 0; i < ticketCount; i++) {
      const ticketId = `T-${String(i).padStart(4, '0')}`
      const assignmentId = `A-${ticketId}-${r}`
      const at = now + (r + 1) * 10_000 + i
      insertAssign.run(assignmentId, ticketId, at)
      const data = {
        status: 'ready' as const,
        summary: `Summary ${ticketId}-${r}`,
        deliverable: {
          kind: (r === 2 ? 'report' : 'document') as 'report' | 'document',
          title: `Deliverable ${ticketId}-${r}`,
          body: `Body for ${ticketId} run ${r}`,
          links: [`https://example.com/${ticketId}/${r}`],
        },
        ...(r === 0 && i % 10 === 0 ? { pr: `https://github.com/org/repo/pull/${1000 + i}` } : {}),
      }
      const rowId = insertReport(db, {
        ticketId,
        assignmentId,
        origin: 'role',
        status: 'ready',
        data,
        at,
      })
      reportDataToInfo.set(JSON.stringify(data), { rowId, ticketId })
    }
  }
  db.exec('COMMIT')

  const ctx = { db, now: () => now + 100_000, projects }

  const measureReportParses = <T>(
    fn: () => T,
  ): {
    result: T
    parseCountByRowId: Map<number, number>
    parsedTicketIds: Set<string>
  } => {
    const parseCountByRowId = new Map<number, number>()
    const parsedTicketIds = new Set<string>()
    const origParse = JSON.parse
    JSON.parse = ((text: string, reviver?: Parameters<typeof JSON.parse>[1]) => {
      if (typeof text === 'string') {
        const info = reportDataToInfo.get(text)
        if (info) {
          parseCountByRowId.set(info.rowId, (parseCountByRowId.get(info.rowId) ?? 0) + 1)
          parsedTicketIds.add(info.ticketId)
        }
      }
      return origParse(text, reviver)
    }) as typeof JSON.parse
    try {
      const result = fn()
      return { result, parseCountByRowId, parsedTicketIds }
    } finally {
      JSON.parse = origParse
    }
  }

  // 1. Sparse project scan: no disqualified ticket may trigger report parsing or title KV lookups.
  const projectScan = instrumentDb(db, () =>
    measureReportParses(() =>
      deliverables(ctx, { project: 'project-29', kind: 'report', limit: 20 }),
    ),
  )
  assert.equal(projectScan.result.result.length, 10)
  for (const tid of projectScan.result.parsedTicketIds) {
    assert.equal(
      ticketMeta.get(tid)?.project,
      'project-29',
      `disqualified ticket ${tid} must not trigger report JSON.parse for project filter`,
    )
  }
  for (const [rowId, count] of projectScan.result.parseCountByRowId) {
    assert.equal(count, 1, `report row ${rowId} parsed ${count} times (expected at most 1)`)
  }
  assert.ok(
    projectScan.titleKeysQueried <= 10,
    `expected <= 10 ticket_title KV lookups for project-29, got ${projectScan.titleKeysQueried}`,
  )

  // 2. Sparse role scan: no disqualified ticket may trigger report parsing or title KV lookups.
  const roleScan = instrumentDb(db, () =>
    measureReportParses(() => deliverables(ctx, { role: 'planner', kind: 'document', limit: 20 })),
  )
  assert.equal(roleScan.result.result.length, 0)
  for (const tid of roleScan.result.parsedTicketIds) {
    assert.equal(
      ticketMeta.get(tid)?.role,
      'planner',
      `disqualified ticket ${tid} must not trigger report JSON.parse for role filter`,
    )
  }
  for (const [rowId, count] of roleScan.result.parseCountByRowId) {
    assert.equal(count, 1, `report row ${rowId} parsed ${count} times (expected at most 1)`)
  }
  assert.ok(
    roleScan.titleKeysQueried <= 60,
    `expected <= 60 ticket_title KV lookups for planner role, got ${roleScan.titleKeysQueried}`,
  )

  // 3. Sparse multi-batch query scan: each report row parsed at most once across all batches.
  const queryScan = measureReportParses(() =>
    deliverables(ctx, { query: 'Ticket Title 299', limit: 20 }),
  )
  assert.equal(queryScan.result.length, 1)
  assert.equal(queryScan.result[0].ticketId, 'T-0299')
  for (const [rowId, count] of queryScan.parseCountByRowId) {
    assert.equal(count, 1, `report row ${rowId} parsed ${count} times during query scan`)
  }
  assert.ok(queryScan.parseCountByRowId.size <= ticketCount * reportsPerTicket)
})

test('deliverables({ reportId, includeBody: true }) resolves non-ready step process reports and ready handoffs while keeping list filters and authz intact', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())
  const now = 1_700_000_000_000
  const ctx = { db, now: () => now, projects: [] }

  const alicePlanId = Number(
    db
      .prepare(
        `INSERT INTO plan (slug, title, summary, body_markdown, status, version, initiator, created_at, updated_at)
         VALUES ('alice-step-plan', 'Alice Step Plan', '', '# Doc', 1, 1, 'alice', ?, ?)`,
      )
      .run(now, now).lastInsertRowid,
  )
  const bobPlanId = Number(
    db
      .prepare(
        `INSERT INTO plan (slug, title, summary, body_markdown, status, version, initiator, created_at, updated_at)
         VALUES ('bob-step-plan', 'Bob Step Plan', '', '# Bob Doc', 1, 1, 'bob', ?, ?)`,
      )
      .run(now, now).lastInsertRowid,
  )

  const insertTicket = db.prepare(
    `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, created_at)
     VALUES (?, ?, '{}', '{}', '[]', NULL, NULL, ?, ?, ?)`,
  )
  const insertAssign = db.prepare(
    `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, accepted, attempt, created_at)
     VALUES (?, ?, 'done', 'work', 'run', '[]', 1, 1, ?)`,
  )
  const insertReport = db.prepare(
    `INSERT INTO report (ticket_id, assignment_id, status, data, at, origin)
     VALUES (?, ?, ?, ?, ?, 'role')`,
  )

  insertTicket.run(
    'T-ALICE-PROC',
    'alice-proc',
    JSON.stringify({ role: 'coder', initiator: 'alice' }),
    alicePlanId,
    now,
  )
  insertTicket.run(
    'T-BOB-PROC',
    'bob-proc',
    JSON.stringify({ role: 'coder', initiator: 'bob' }),
    bobPlanId,
    now,
  )

  const statusIds: Record<string, number> = {}
  const statuses = ['waiting', 'blocked', 'failed', 'dropped'] as const
  for (let i = 0; i < statuses.length; i++) {
    const st = statuses[i]
    const aid = `A-alice-${st}`
    insertAssign.run(aid, 'T-ALICE-PROC', now + i * 10)
    statusIds[st] = Number(
      insertReport.run(
        'T-ALICE-PROC',
        aid,
        st,
        JSON.stringify({
          status: st,
          summary: `Detailed ${st} process body`,
          deliverable: {
            kind: 'handoff',
            title: `Process ${st}`,
            body: `Full markdown body for ${st} step report`,
          },
        }),
        now + i * 10 + 1,
      ).lastInsertRowid,
    )
  }

  // Also a ready handoff without PR (appears in stepReports, excluded from deliverables list)
  insertAssign.run('A-alice-handoff', 'T-ALICE-PROC', now + 100)
  const readyHandoffId = Number(
    insertReport.run(
      'T-ALICE-PROC',
      'A-alice-handoff',
      'ready',
      JSON.stringify({
        status: 'ready',
        summary: 'Ready handoff summary',
        deliverable: {
          kind: 'handoff',
          title: 'Ready Handoff',
          body: 'Full markdown body for ready handoff',
        },
      }),
      now + 101,
    ).lastInsertRowid,
  )

  // Progress report must never be returned even by reportId
  insertAssign.run('A-alice-progress', 'T-ALICE-PROC', now + 200)
  const progressId = Number(
    insertReport.run(
      'T-ALICE-PROC',
      'A-alice-progress',
      'progress',
      JSON.stringify({ status: 'progress', summary: 'still working' }),
      now + 201,
    ).lastInsertRowid,
  )

  // Bob's blocked report for cross-user authorization check
  insertAssign.run('A-bob-blocked', 'T-BOB-PROC', now + 300)
  const bobBlockedId = Number(
    insertReport.run(
      'T-BOB-PROC',
      'A-bob-blocked',
      'blocked',
      JSON.stringify({
        status: 'blocked',
        summary: 'Bob private blocked body',
      }),
      now + 301,
    ).lastInsertRowid,
  )

  // 1. Existing list query (without reportId) must remain unchanged and exclude all non-ready & handoff reports
  assert.deepEqual(deliverables(ctx), [])

  // 2. Single-report lookup by reportId resolves every non-ready status and ready handoff with full body
  for (const st of statuses) {
    const items = deliverables(ctx, {
      reportId: statusIds[st],
      includeBody: true,
      limit: 1,
      initiator: 'alice',
    })
    assert.equal(items.length, 1, `expected reportId lookup for status=${st}`)
    assert.equal(items[0].reportId, statusIds[st])
    assert.equal(items[0].status, st)
    assert.equal(items[0].body, `Full markdown body for ${st} step report`)
    assert.equal(items[0].hasBody, true)
  }

  const handoffItems = deliverables(ctx, {
    reportId: readyHandoffId,
    includeBody: true,
    limit: 1,
    initiator: 'alice',
  })
  assert.equal(handoffItems.length, 1)
  assert.equal(handoffItems[0].reportId, readyHandoffId)
  assert.equal(handoffItems[0].body, 'Full markdown body for ready handoff')

  // 3. Progress report is still rejected
  assert.deepEqual(deliverables(ctx, { reportId: progressId, includeBody: true, limit: 1 }), [])

  // 4. Initiator and planId scoping cannot be bypassed
  assert.deepEqual(
    deliverables(ctx, {
      reportId: statusIds.blocked,
      includeBody: true,
      limit: 1,
      initiator: 'bob',
    }),
    [],
  )
  assert.deepEqual(
    deliverables(ctx, {
      reportId: bobBlockedId,
      includeBody: true,
      limit: 1,
      initiator: 'alice',
    }),
    [],
  )
  assert.deepEqual(
    deliverables(ctx, {
      reportId: statusIds.blocked,
      includeBody: true,
      limit: 1,
      planId: bobPlanId,
    }),
    [],
  )
})

test('listDeliverableReportRows paginates identical timestamps in exact descending (at, id) order', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  const timestamps = [
    1_700_000_001_000, 1_700_000_001_000, 1_700_000_001_000, 1_700_000_002_000, 1_700_000_002_000,
    1_700_000_002_000, 1_700_000_002_000, 1_700_000_003_000,
  ]
  const insertedIds: number[] = []

  for (let i = 0; i < timestamps.length; i++) {
    const ticketId = `T-TIE-${i}`
    const assignmentId = `A-TIE-${i}`
    const at = timestamps[i]
    db.prepare(
      `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
       VALUES (?, ?, '{}', '[]', '{}', NULL, ?)`,
    ).run(ticketId, ticketId.toLowerCase(), at)
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
       VALUES (?, ?, 'work', 'done', '', ?)`,
    ).run(assignmentId, ticketId, at)
    const id = insertReport(db, {
      ticketId,
      assignmentId,
      origin: 'role',
      status: 'ready',
      data: {
        status: 'ready',
        summary: `Summary ${i}`,
        deliverable: { kind: 'document', title: `Doc ${i}`, body: `Body ${i}` },
      },
      at,
    })
    insertedIds.push(id)
  }

  const expected = listDeliverableReportRows(db)
  assert.equal(expected.length, insertedIds.length)
  for (let i = 1; i < expected.length; i++) {
    const prev = expected[i - 1]
    const curr = expected[i]
    assert.ok(
      prev.at > curr.at || (prev.at === curr.at && prev.id > curr.id),
      `expected descending (at, id) order at index ${i}`,
    )
  }

  for (const pageSize of [1, 2, 3, 5]) {
    const paginated: typeof expected = []
    let beforeAt: number | undefined
    let beforeId: number | undefined
    while (true) {
      const batch = listDeliverableReportRows(db, { beforeAt, beforeId, limit: pageSize })
      paginated.push(...batch)
      if (batch.length < pageSize) break
      const last = batch[batch.length - 1]
      beforeAt = last.at
      beforeId = last.id
    }
    assert.deepEqual(
      paginated.map((r) => ({ id: r.id, at: r.at })),
      expected.map((r) => ({ id: r.id, at: r.at })),
      `paginated results with limit=${pageSize} must match full scan`,
    )
  }
})

test('listDeliverableReportRows cursor query seeks report_status_at index on (status, at)', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())

  const at = 1_700_000_000_000
  db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
     VALUES ('T-PLAN', 't-plan', '{}', '[]', '{}', NULL, ?)`,
  ).run(at)
  db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES ('A-PLAN', 'T-PLAN', 'work', 'done', '', ?)`,
  ).run(at)
  const reportId = insertReport(db, {
    ticketId: 'T-PLAN',
    assignmentId: 'A-PLAN',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'ok',
      deliverable: { kind: 'document', title: 'Plan Test', body: 'Body' },
    },
    at,
  })

  let capturedSql: string | undefined
  let capturedParams: unknown[] = []
  const origPrepare = db.prepare.bind(db)
  db.prepare = ((sql: string) => {
    const stmt = origPrepare(sql)
    const origAll = stmt.all.bind(stmt)
    stmt.all = ((...params: unknown[]) => {
      if (/\bFROM\s+report\s+r\b/i.test(sql)) {
        capturedSql = sql
        capturedParams = params
      }
      return origAll(...(params as Parameters<typeof origAll>))
    }) as typeof stmt.all
    return stmt
  }) as Db['prepare']

  try {
    listDeliverableReportRows(db, { beforeAt: at + 1000, beforeId: reportId + 1, limit: 50 })
  } finally {
    db.prepare = origPrepare
  }

  assert.ok(capturedSql, 'expected listDeliverableReportRows to query report table')
  const planRows = db
    .prepare(`EXPLAIN QUERY PLAN ${capturedSql}`)
    .all(...(capturedParams as Array<string | number>)) as Array<{ detail: string }>
  const reportStep = planRows.find((row) => row.detail.includes('report_status_at'))
  assert.ok(
    reportStep,
    `expected query plan to use report_status_at index, got: ${JSON.stringify(planRows)}`,
  )
  assert.match(
    reportStep.detail,
    /USING INDEX report_status_at \(status=\? AND at<\?\)/,
    `expected report_status_at index to bind both status=? and at<?, got: ${reportStep.detail}`,
  )
})

test('deliverables(reportId) does not fall back to step-process mutation for formal ready deliverables failing filters', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())
  const now = 1_700_000_000_000

  db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, created_at)
     VALUES ('T-FORMAL-1', 'formal-1', '{}', '[]', '{}', ?, ?),
            ('T-FORMAL-2', 'formal-2', '{}', '[]', '{}', ?, ?)`,
  ).run(
    JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
    now,
    JSON.stringify({ role: 'coder', project: 'alpha', initiator: 'alice' }),
    now + 1,
  )
  db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES ('A-FORMAL-1', 'T-FORMAL-1', 'coder', 'done', '', ?),
            ('A-FORMAL-2', 'T-FORMAL-2', 'coder', 'done', '', ?)`,
  ).run(now, now + 1)

  // Formal ready deliverable with PR + deliverable.kind='handoff' -> normalized formal kind is 'pr'.
  const prHandoffReportId = insertReport(db, {
    ticketId: 'T-FORMAL-1',
    assignmentId: 'A-FORMAL-1',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'Opened PR with handoff metadata',
      pr: 'https://github.com/org/repo/pull/42',
      deliverable: {
        kind: 'handoff',
        title: 'Formal PR Deliverable',
        body: 'Formal PR markdown body',
      },
    },
    at: now + 10,
  })

  // Formal ready PR-only deliverable with summary only (no deliverable.body).
  const prSummaryOnlyReportId = insertReport(db, {
    ticketId: 'T-FORMAL-2',
    assignmentId: 'A-FORMAL-2',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'UNIQUE_SUMMARY_ONLY_TOKEN_98765',
      pr: 'https://github.com/org/repo/pull/43',
    },
    at: now + 20,
  })

  const ctx = { db, now: () => now + 100 }

  // Baseline: unfiltered lookup returns the formal deliverable with kind='pr' and body preserved.
  const formalPr = deliverables(ctx, {
    reportId: prHandoffReportId,
    includeBody: true,
    limit: 1,
  })
  assert.equal(formalPr.length, 1)
  assert.equal(formalPr[0].kind, 'pr')
  assert.equal(formalPr[0].body, 'Formal PR markdown body')

  // Mismatched kind/role/project must return [] rather than mutating via step-process fallback.
  assert.deepEqual(
    deliverables(ctx, {
      reportId: prHandoffReportId,
      kind: 'handoff',
      includeBody: true,
      limit: 1,
    }),
    [],
  )
  assert.deepEqual(
    deliverables(ctx, {
      reportId: prHandoffReportId,
      role: 'reviewer',
      includeBody: true,
      limit: 1,
    }),
    [],
  )
  assert.deepEqual(
    deliverables(ctx, {
      reportId: prHandoffReportId,
      project: 'beta',
      includeBody: true,
      limit: 1,
    }),
    [],
  )

  // PR-only report queried by its summary text must return [] rather than promoting summary into body.
  assert.deepEqual(
    deliverables(ctx, {
      reportId: prSummaryOnlyReportId,
      query: 'UNIQUE_SUMMARY_ONLY_TOKEN_98765',
      includeBody: true,
      limit: 1,
    }),
    [],
  )
})

test('deliverables(reportId, planId) isolates cross-plan PR collisions for curated and execution artifacts', (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())
  const now = 1_700_000_000_000

  const plan1Id = Number(
    db
      .prepare(
        `INSERT INTO plan (slug, title, status, body_markdown, initiator, created_at, updated_at)
         VALUES ('plan-1', 'Plan 1', 'completed', '# Plan 1', 'alice', ?, ?)`,
      )
      .run(now, now).lastInsertRowid,
  )
  const plan2Id = Number(
    db
      .prepare(
        `INSERT INTO plan (slug, title, status, body_markdown, initiator, created_at, updated_at)
         VALUES ('plan-2', 'Plan 2', 'completed', '# Plan 2', 'alice', ?, ?)`,
      )
      .run(now + 1, now + 1).lastInsertRowid,
  )

  // Cross-plan curated PR collision: Plan 2 has a newer curated artifact pointing to the same PR URL.
  const sharedCuratedPr = 'https://github.com/org/repo/pull/777'
  const plan1Curated = upsertPlanArtifact(db, {
    planId: plan1Id,
    key: 'shared-pr',
    kind: 'pr',
    title: 'Plan 1 Curated PR',
    body: 'Plan 1 curated body',
    pr: sharedCuratedPr,
    at: now + 100,
  })
  upsertPlanArtifact(db, {
    planId: plan2Id,
    key: 'shared-pr',
    kind: 'pr',
    title: 'Plan 2 Newer Curated PR',
    body: 'Plan 2 curated body',
    pr: sharedCuratedPr,
    at: now + 200,
  })
  const plan1CuratedReportId = -(1_000_000 + plan1Curated.id)

  // Cross-plan execution PR collision: Plan 2 has a newer execution report pointing to the same PR URL.
  const sharedExecPr = 'https://github.com/org/repo/pull/778'
  db.prepare(
    `INSERT INTO ticket (id, short_name, channel, follows, mandate, placement, plan_id, created_at)
     VALUES ('T-P1-EXEC', 'p1-exec', '{}', '[]', '{}', ?, ?, ?),
            ('T-P2-EXEC', 'p2-exec', '{}', '[]', '{}', ?, ?, ?)`,
  ).run(
    JSON.stringify({ role: 'coder', initiator: 'alice' }),
    plan1Id,
    now + 10,
    JSON.stringify({ role: 'coder', initiator: 'alice' }),
    plan2Id,
    now + 20,
  )
  db.prepare(
    `INSERT INTO assignment (id, ticket_id, role, status, prompt, created_at)
     VALUES ('A-P1-EXEC', 'T-P1-EXEC', 'coder', 'done', '', ?),
            ('A-P2-EXEC', 'T-P2-EXEC', 'coder', 'done', '', ?)`,
  ).run(now + 10, now + 20)

  const plan1ExecReportId = insertReport(db, {
    ticketId: 'T-P1-EXEC',
    assignmentId: 'A-P1-EXEC',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'Plan 1 exec summary',
      pr: sharedExecPr,
      deliverable: {
        kind: 'pr',
        title: 'Plan 1 Exec PR',
        body: 'Plan 1 exec body',
      },
    },
    at: now + 100,
  })
  insertReport(db, {
    ticketId: 'T-P2-EXEC',
    assignmentId: 'A-P2-EXEC',
    origin: 'role',
    status: 'ready',
    data: {
      status: 'ready',
      summary: 'Plan 2 exec summary',
      pr: sharedExecPr,
      deliverable: {
        kind: 'pr',
        title: 'Plan 2 Newer Exec PR',
        body: 'Plan 2 exec body',
      },
    },
    at: now + 200,
  })

  const ctx = { db, now: () => now + 500 }

  // With planId scoping, Plan 1's curated and execution artifacts retain their own bodies despite Plan 2's newer PR.
  const plan1CuratedRes = deliverables(ctx, {
    reportId: plan1CuratedReportId,
    planId: plan1Id,
    includeBody: true,
    limit: 1,
  })
  assert.equal(plan1CuratedRes.length, 1)
  assert.equal(plan1CuratedRes[0].reportId, plan1CuratedReportId)
  assert.equal(plan1CuratedRes[0].body, 'Plan 1 curated body')

  const plan1ExecRes = deliverables(ctx, {
    reportId: plan1ExecReportId,
    planId: plan1Id,
    includeBody: true,
    limit: 1,
  })
  assert.equal(plan1ExecRes.length, 1)
  assert.equal(plan1ExecRes[0].reportId, plan1ExecReportId)
  assert.equal(plan1ExecRes[0].body, 'Plan 1 exec body')
})
