import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { DatabaseSync } from 'node:sqlite'
import type { SourceEvent } from '../../src/domain/source.ts'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import { guiSource } from '../../src/adapters/sources/gui.ts'
import { appendConversation, readConversationPage } from '../../src/hub/store/conversation.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import { tx } from '../../src/hub/store/db.ts'
import { buildL0Brief } from '../../src/hub/inspect/brief.ts'
import { createUserQuestionInTx } from '../../src/hub/orchestration/questions.ts'
import {
  completePlanForAcceptance,
  requestPlanReapproval,
} from '../../src/hub/orchestration/plans/plans.ts'
import { applyReport } from '../../src/hub/engine/reports.ts'
import { reopenTicket } from '../../src/hub/engine/assignments.ts'
import type { Ctx } from '../../src/hub/engine/context.ts'
import type { Report } from '../../src/protocol/assignment.ts'
import { DEFAULT_SETTINGS, DEFAULT_TIMING, type RoleConfig } from '../../src/config/defaults.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'
import {
  SNOOZE_MAX_DURATION_MS,
  SNOOZE_TARGET_CODE,
  activeSnoozeMap,
} from '../../src/hub/services/snooze.ts'
import { ScriptedAgent, readyWithPr, tempDbPath } from '../support/fakes.ts'

const SOLO_ROLE: RoleConfig = {
  name: 'coder',
  collaboration: 'solo',
  prompt: 'Do the work.',
  model: { provider: { name: 'stub', kind: 'approved_saas' }, modelId: 'm1' },
  workers: ['coder-worker'],
}

function guiInstruct(
  requestId: string,
  text: string,
  login = 'alice',
  thread?: string,
): SourceEvent {
  return {
    source: 'gui',
    kind: 'instruct',
    requestId,
    login,
    text,
    ...(thread ? { thread } : {}),
  } as SourceEvent
}

function guiReply(requestId: string, text: string, thread: string, login = 'alice'): SourceEvent {
  return { source: 'gui', kind: 'reply', requestId, login, text, thread } as SourceEvent
}

class CapturingMainSession implements MainSession {
  engine!: SessionEngine
  onRoute: (cands: Candidate[]) => Route[]
  constructor(onRoute: (cands: Candidate[]) => Route[]) {
    this.onRoute = onRoute
  }
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(cands: Candidate[]): Promise<Route[]> {
    return this.onRoute(cands)
  }
}

test('snooze persists integer target_kind (0/1/2), hydrates views, hides items in L0 brief, and expires on hub.drain()', async (t) => {
  let now = 1_700_000_000_000
  const dbPath = tempDbPath()
  const mainSession = new CapturingMainSession((cands) =>
    cands.map((c) => ({
      triggerId: c.triggerId,
      decision: 'accept' as const,
      shortName: 'need review task',
      role: 'coder',
    })),
  )
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice', 'bob'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession,
    roles: [SOLO_ROLE],
    executor: new Runner({
      agent: new ScriptedAgent(() => [
        { type: 'text', text: 'working' },
        { type: 'report', status: 'blocked', summary: 'need human review decision' },
        { type: 'turn_end' },
      ]),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  const aliceToken = hub.users.add('alice', { admin: true })
  const api = createClientApi(hub.apiDeps)
  const apiSrv = createServer((req, res) => api.clientApi(req, res))
  apiSrv.on('upgrade', api.clientWs)
  await new Promise<void>((r) => apiSrv.listen(0, '127.0.0.1', r))
  const wsPort = (apiSrv.address() as AddressInfo).port
  const ws = new WebSocket(
    `ws://127.0.0.1:${wsPort}/api/v1/ws?token=${encodeURIComponent(aliceToken)}`,
  )
  await new Promise<void>((r) => ws.addEventListener('open', () => r()))
  const changeEvents: {
    event?: string
    kind?: string
    ticketId?: string
    planId?: number
    questionId?: string
  }[] = []
  ws.addEventListener('message', (ev) => {
    const msg = JSON.parse(String(ev.data)) as {
      event?: string
      kind?: string
      ticketId?: string
      planId?: number
      questionId?: string
    }
    if (msg.event === 'hub.changed') changeEvents.push(msg)
  })
  t.after(async () => {
    ws.close()
    apiSrv.closeAllConnections()
    await new Promise<void>((r) => apiSrv.close(() => r()))
  })

  // 1) Create a ticket in person/review phase
  hub.receive(guiInstruct('r-snooze-1', 'review PR'))
  await hub.drain()
  const allTickets = hub.tickets()
  assert.equal(allTickets.length, 1)
  const ticketId = allTickets[0]!.id
  assert.equal(allTickets[0]!.phase, 'person/blocked')

  // 2) Create a plan in pending_review
  const createdPlan = hub.createPlan({
    title: 'Snooze Plan',
    slug: 'snooze-plan',
    bodyMarkdown: 'Plan details',
    initiator: 'alice',
    status: 'pending_review',
    steps: [{ stepKey: 's1', title: 'Step 1', role: 'coder', description: 'Do step 1' }],
  })
  assert.equal(createdPlan.ok, true)
  const planId = createdPlan.plan.id

  // 3) Create a human question + append a conversation card to test conversation hydration
  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const qCard = tx(db, () => {
    const q = createUserQuestionInTx(
      { db, now: () => now },
      {
        callerKind: 'router',
        ticketId,
        initiator: 'alice',
        title: 'Need decision',
        questions: [
          {
            id: 'q1',
            prompt: 'Proceed?',
            options: [{ key: 'yes', label: 'Yes' }],
            multiSelect: false,
          },
        ],
      },
    )
    appendConversation(db, () => now, {
      speaker: 'router',
      author: 'router',
      to: 'main',
      ticketId,
      questionCard: q,
      text: 'Please choose',
    })
    return q
  })

  // Un-snoozed L0 brief via SessionEngine.buildBrief() includes ticket, plan, and question under PERSON
  const briefBefore = mainSession.engine.buildBrief?.() ?? ''
  assert.ok(briefBefore.includes(ticketId))
  assert.ok(briefBefore.includes(`plan#${planId}`))
  assert.ok(briefBefore.includes(`Q#${qCard.questionId}`))

  // Snooze all 3 targets
  const untilTicket = now + 3_600_000
  const untilPlan = now + 7_200_000
  const untilQuestion = now + 10_800_000
  const admin = { login: 'alice', admin: true }
  assert.equal(
    hub.setSnooze({
      targetKind: 'ticket',
      targetId: ticketId,
      snoozedUntil: untilTicket,
      by: admin,
    }).ok,
    true,
  )
  assert.equal(
    hub.setSnooze({
      targetKind: 'plan',
      targetId: String(planId),
      snoozedUntil: untilPlan,
      by: admin,
    }).ok,
    true,
  )
  assert.equal(
    hub.setSnooze({
      targetKind: 'question',
      targetId: qCard.questionId,
      snoozedUntil: untilQuestion,
      by: admin,
    }).ok,
    true,
  )

  // Verify SQLite materialized integer target_kind column values (0, 1, 2)
  const rawRows = db
    .prepare(
      'SELECT typeof(target_kind) AS kindType, target_kind AS kindCode, target_id FROM attention_snooze ORDER BY target_kind',
    )
    .all() as { kindType: string; kindCode: number; target_id: string }[]
  assert.deepEqual(
    rawRows.map((r) => ({ ...r })),
    [
      { kindType: 'integer', kindCode: SNOOZE_TARGET_CODE.ticket, target_id: ticketId },
      { kindType: 'integer', kindCode: SNOOZE_TARGET_CODE.plan, target_id: String(planId) },
      { kindType: 'integer', kindCode: SNOOZE_TARGET_CODE.question, target_id: qCard.questionId },
    ],
  )

  // Verify view hydration
  assert.equal(hub.ticket(ticketId)?.snoozedUntil, untilTicket)
  assert.equal(hub.tickets().find((x) => x.id === ticketId)?.snoozedUntil, untilTicket)
  assert.equal(hub.listPlans().find((x) => x.id === planId)?.snoozedUntil, untilPlan)
  assert.equal(hub.getPlan(planId)?.snoozedUntil, untilPlan)
  assert.equal(
    hub.listQuestions({ status: 'pending' }).find((x) => x.questionId === qCard.questionId)
      ?.snoozedUntil,
    untilQuestion,
  )
  const pageSnoozed = readConversationPage(db, { to: 'main', now })
  const hydratedCard = pageSnoozed.items.find(
    (i) => i.questionCard?.questionId === qCard.questionId,
  )?.questionCard
  assert.equal(hydratedCard?.snoozedUntil, untilQuestion)

  // Verify buildL0Brief & SessionEngine.buildBrief omit all 3 snoozed items from PERSON
  const directBrief = buildL0Brief(
    { db, now: () => now, roles: [SOLO_ROLE], projects: [] },
    { activeSnoozes: activeSnoozeMap(db, now) },
  )
  assert.ok(!directBrief.includes(ticketId), 'snoozed ticket omitted from PERSON')
  assert.ok(!directBrief.includes(`plan#${planId}`), 'snoozed plan omitted from PERSON')
  assert.ok(!directBrief.includes(`Q#${qCard.questionId}`), 'snoozed question omitted from PERSON')

  const engineBriefSnoozed = mainSession.engine.buildBrief?.() ?? ''
  assert.ok(!engineBriefSnoozed.includes(ticketId))
  assert.ok(!engineBriefSnoozed.includes(`plan#${planId}`))
  assert.ok(!engineBriefSnoozed.includes(`Q#${qCard.questionId}`))

  // Advance clock past ticket snooze, run hub.drain() -> expires only ticket
  now = untilTicket + 1
  changeEvents.length = 0
  await hub.drain()
  await new Promise((r) => setTimeout(r, 10))

  assert.equal(hub.ticket(ticketId)?.snoozedUntil, undefined)
  assert.equal(hub.getPlan(planId)?.snoozedUntil, untilPlan)
  assert.equal(
    hub.listQuestions({ status: 'pending' }).find((x) => x.questionId === qCard.questionId)
      ?.snoozedUntil,
    untilQuestion,
  )
  assert.ok(changeEvents.some((e) => e.kind === 'snooze' && e.ticketId === ticketId))

  const expiredJournal = db
    .prepare(
      "SELECT data FROM journal WHERE kind = 'attention.unsnoozed' AND ticket_id = ? ORDER BY seq DESC LIMIT 1",
    )
    .get(ticketId) as { data: string } | undefined
  assert.ok(expiredJournal)
  assert.equal(JSON.parse(expiredJournal.data).reason, 'expired')

  const briefAfterTicketExpiry = mainSession.engine.buildBrief?.() ?? ''
  assert.ok(briefAfterTicketExpiry.includes(ticketId), 'expired ticket reappears in L0 brief')
  assert.ok(!briefAfterTicketExpiry.includes(`plan#${planId}`), 'non-expired plan remains hidden')
})

test('snooze auto-clears on non-progress report, human reply/reopen, new question, and plan escalation', async (t) => {
  const now = 1_700_000_000_000
  const dbPath = tempDbPath()
  const threadTickets = new Map<string, string>()
  const blockedScript: AgentEvent[] = [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'blocked', summary: 'need human decision' },
    { type: 'turn_end' },
  ]
  const doneScript: AgentEvent[] = [
    { type: 'text', text: 'finishing' },
    { type: 'report', status: 'ready', summary: 'all done' },
    { type: 'turn_end' },
  ]
  const queue = [blockedScript, doneScript, doneScript]
  const runner = new Runner({
    agent: new ScriptedAgent(() => queue.shift() ?? doneScript),
    workRoot: tempDbPath() + '.work',
  })
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: {
      route: async (cands) =>
        cands.map((c) => {
          const existingId = threadTickets.get(c.threadId)
          if (existingId) {
            return { triggerId: c.triggerId, decision: 'attach' as const, ticketId: existingId }
          }
          return {
            triggerId: c.triggerId,
            decision: 'accept' as const,
            shortName: 'auto unsnooze ticket',
            role: 'coder',
          }
        }),
    },
    roles: [SOLO_ROLE],
    executor: runner,
  })
  t.after(() => hub.close())
  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const admin = { login: 'alice', admin: true }
  const ctxLike: Ctx = {
    db,
    now: () => now,
    sources: new Map(),
    mainSession: { route: async () => [] },
    executor: runner,
    allowlist: ['alice'],
    settings: DEFAULT_SETTINGS,
    roles: [SOLO_ROLE],
    projects: [],
    timing: DEFAULT_TIMING,
    rules: [],
    policyVersion: 'test',
  }

  // Create ticket 1 on gui:t1
  hub.receive(guiInstruct('r-auto-1', 'do task', 'alice', 'gui:t1'))
  await hub.drain()
  const tid1 = hub.tickets()[0]!.id
  threadTickets.set('gui:t1', tid1)

  // Snooze tid1 and send human reply attaching to it -> auto-unsnoozes
  assert.equal(
    hub.setSnooze({
      targetKind: 'ticket',
      targetId: tid1,
      snoozedUntil: now + 3_600_000,
      by: admin,
    }).ok,
    true,
  )
  assert.ok(hub.ticket(tid1)?.snoozedUntil)
  hub.receive(guiReply('r-auto-2', 'follow up', 'gui:t1'))
  await hub.drain()
  assert.equal(
    hub.ticket(tid1)?.snoozedUntil,
    undefined,
    'human reply attaching to ticket auto-unsnoozes',
  )

  // Close, snooze, and reopen manually -> auto-unsnoozes
  hub.closeTicket(tid1, admin)
  assert.equal(
    hub.setSnooze({
      targetKind: 'ticket',
      targetId: tid1,
      snoozedUntil: now + 3_600_000,
      by: admin,
    }).ok,
    true,
  )
  assert.equal(reopenTicket(ctxLike, tid1, admin, 'gui:t1'), 'reopened')
  assert.equal(hub.ticket(tid1)?.snoozedUntil, undefined, 'reopenTicket auto-unsnoozes')

  // Create ticket 2 and verify progress report preserves snooze while non-progress report clears it
  hub.receive(guiInstruct('r-auto-3', 'task two', 'alice', 'gui:t2'))
  await hub.drain()
  const tid2 = hub.tickets().find((x) => x.id !== tid1)!.id
  assert.equal(
    hub.setSnooze({
      targetKind: 'ticket',
      targetId: tid2,
      snoozedUntil: now + 3_600_000,
      by: admin,
    }).ok,
    true,
  )

  const aId = 'assign-progress-check'
  db.prepare(
    "INSERT INTO assignment (id, ticket_id, role, status, prompt, context, created_at) VALUES (?, ?, 'work', 'running', 'p', '[]', ?)",
  ).run(aId, tid2, now)
  const progReport: Report = { status: 'progress', summary: 'still working' }
  applyReport(ctxLike, aId, progReport)
  assert.ok(hub.ticket(tid2)?.snoozedUntil, 'progress report keeps snooze intact')

  const blockedReport: Report = { status: 'blocked', summary: 'need user choice' }
  applyReport(ctxLike, aId, blockedReport)
  assert.equal(
    hub.ticket(tid2)?.snoozedUntil,
    undefined,
    'non-progress report auto-unsnoozes ticket',
  )

  // New question on ticket 2 clears ticket 2 snooze
  assert.equal(
    hub.setSnooze({
      targetKind: 'ticket',
      targetId: tid2,
      snoozedUntil: now + 3_600_000,
      by: admin,
    }).ok,
    true,
  )
  tx(db, () => {
    createUserQuestionInTx(ctxLike, {
      callerKind: 'router',
      ticketId: tid2,
      initiator: 'alice',
      questions: [
        { id: 'q1', prompt: 'Pick one', options: [{ key: 'a', label: 'A' }], multiSelect: false },
      ],
    })
  })
  assert.equal(
    hub.ticket(tid2)?.snoozedUntil,
    undefined,
    'new question on ticket auto-unsnoozes ticket',
  )

  // Plan snooze auto-clears on escalation (requestPlanReapproval & completePlanForAcceptance)
  const pCreated = hub.createPlan({
    title: 'Escalation Plan',
    slug: 'esc-plan',
    bodyMarkdown: 'Plan text',
    initiator: 'alice',
    status: 'pending_review',
    steps: [{ stepKey: 's1', title: 'Step 1', role: 'coder', description: 'Go' }],
  })
  assert.equal(pCreated.ok, true)
  const planId = pCreated.plan.id
  hub.executePlan(planId, { mode: 'auto', by: admin })
  assert.equal(
    hub.setSnooze({
      targetKind: 'plan',
      targetId: String(planId),
      snoozedUntil: now + 3_600_000,
      by: admin,
    }).ok,
    true,
  )
  assert.ok(hub.getPlan(planId)?.snoozedUntil)
  const reap = requestPlanReapproval(ctxLike, planId, {
    reason: 'Scope expanded',
    changeSummary: 'Added step',
  })
  assert.equal(reap.ok, true)
  assert.equal(
    hub.getPlan(planId)?.snoozedUntil,
    undefined,
    'requestPlanReapproval auto-unsnoozes plan',
  )

  db.prepare('UPDATE plan SET status = 2 WHERE id = ?').run(planId)
  assert.equal(
    hub.setSnooze({
      targetKind: 'plan',
      targetId: String(planId),
      snoozedUntil: now + 3_600_000,
      by: admin,
    }).ok,
    true,
  )
  const comp = completePlanForAcceptance(ctxLike, planId, { completionSummary: 'All done' })
  assert.equal(comp.ok, true)
  assert.equal(
    hub.getPlan(planId)?.snoozedUntil,
    undefined,
    'completePlanForAcceptance auto-unsnoozes plan',
  )
})

test('HTTP GET/POST /api/v1/snooze validates input, enforces ownership, and clears snoozes', async (t) => {
  const now = 1_700_000_000_000
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice', 'bob'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: {
      route: async (cands) =>
        cands.map((c) => ({
          triggerId: c.triggerId,
          decision: 'accept' as const,
          shortName: 'http snooze',
          role: 'coder',
        })),
    },
    roles: [SOLO_ROLE],
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/7')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  const aliceToken = hub.users.add('alice', { admin: true })
  const bobToken = hub.users.add('bob', { admin: false })

  const api = createClientApi(hub.apiDeps)
  const apiSrv = createServer((req, res) => api.clientApi(req, res))
  await new Promise<void>((r) => apiSrv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => apiSrv.close(() => r())))
  const apiUrl = `http://127.0.0.1:${(apiSrv.address() as AddressInfo).port}/api/v1`

  hub.receive(guiInstruct('r-alice', 'alice work', 'alice'))
  hub.receive(guiInstruct('r-bob', 'bob work', 'bob'))
  await hub.drain()
  const all = hub.tickets()
  assert.equal(all.length, 2)
  const db = new DatabaseSync(dbPath)
  t.after(() => db.close())
  const tAlice = all.find((x) => {
    const row = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(x.id) as {
      placement: string
    }
    return JSON.parse(row.placement).initiator === 'alice'
  })!.id
  const tBob = all.find((x) => x.id !== tAlice)!.id

  // 400 validations
  const badKindRes = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'invalid', targetId: tAlice, snoozedUntil: now + 60_000 }),
  })
  assert.equal(badKindRes.status, 400)

  const pastRes = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: tAlice, snoozedUntil: now - 1 }),
  })
  assert.equal(pastRes.status, 400)

  const tooLongRes = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      targetKind: 'ticket',
      targetId: tAlice,
      snoozedUntil: now + SNOOZE_MAX_DURATION_MS + 1000,
    }),
  })
  assert.equal(tooLongRes.status, 400)

  // 404 unknown target
  const missingRes = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      targetKind: 'ticket',
      targetId: 'T-missing',
      snoozedUntil: now + 60_000,
    }),
  })
  assert.equal(missingRes.status, 404)

  // 403 non-admin bob cannot snooze alice's ticket
  const forbiddenRes = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${bobToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: tAlice, snoozedUntil: now + 60_000 }),
  })
  assert.equal(forbiddenRes.status, 403)

  // Alice snoozes her ticket, Bob snoozes his own ticket
  const untilAlice = now + 3_600_000
  const untilBob = now + 7_200_000
  const setAlice = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: tAlice, snoozedUntil: untilAlice }),
  })
  assert.equal(setAlice.status, 200)
  const setBob = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${bobToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: tBob, snoozedUntil: untilBob }),
  })
  assert.equal(setBob.status, 200)

  // GET /api/v1/snooze: admin sees 2, non-admin bob sees only his 1
  const listAdminRes = await fetch(`${apiUrl}/snooze?targetKind=ticket`, {
    headers: { authorization: `Bearer ${aliceToken}` },
  })
  assert.equal(listAdminRes.status, 200)
  const listAdminBody = (await listAdminRes.json()) as { items: { targetId: string }[] }
  assert.equal(listAdminBody.items.length, 2)

  const listBobRes = await fetch(`${apiUrl}/snooze`, {
    headers: { authorization: `Bearer ${bobToken}` },
  })
  assert.equal(listBobRes.status, 200)
  const listBobBody = (await listBobRes.json()) as { items: { targetId: string }[] }
  assert.deepEqual(
    listBobBody.items.map((i) => i.targetId),
    [tBob],
  )

  // Clear via snoozedUntil: null and clear: true
  const clearNull = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${bobToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: tBob, snoozedUntil: null }),
  })
  assert.equal(clearNull.status, 200)
  assert.equal(((await clearNull.json()) as { cleared: boolean }).cleared, true)
  assert.equal(hub.ticket(tBob)?.snoozedUntil, undefined)

  const clearFlag = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: tAlice, clear: true }),
  })
  assert.equal(clearFlag.status, 200)
  assert.equal(((await clearFlag.json()) as { cleared: boolean }).cleared, true)
  assert.equal(hub.ticket(tAlice)?.snoozedUntil, undefined)
})

test('snooze rejects HTTP GET mutations with 405 and readonly_debug mutations with 403 across HTTP and WebSocket', async (t) => {
  const now = 1_700_000_000_000
  const dbPath = tempDbPath()
  const hub = openHub({
    dbPath,
    now: () => now,
    allowlist: ['alice', 'bob'],
    sources: [guiSource({ deliver: () => {} })],
    mainSession: {
      route: async (cands) =>
        cands.map((c) => ({
          triggerId: c.triggerId,
          decision: 'accept' as const,
          shortName: 'snooze guard',
          role: 'coder',
        })),
    },
    roles: [SOLO_ROLE],
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/8')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  t.after(() => hub.close())

  const aliceToken = hub.users.add('alice', { admin: true })
  const readonlyToken = hub.users.add('bob', { scope: 'readonly_debug' })

  const openSockets: WebSocket[] = []
  const api = createClientApi(hub.apiDeps)
  const apiSrv = createServer((req, res) => api.clientApi(req, res))
  apiSrv.on('upgrade', api.clientWs)
  await new Promise<void>((r) => apiSrv.listen(0, '127.0.0.1', r))
  t.after(async () => {
    for (const sock of openSockets) sock.close()
    apiSrv.closeAllConnections()
    await new Promise<void>((r) => apiSrv.close(() => r()))
  })
  const port = (apiSrv.address() as AddressInfo).port
  const apiUrl = `http://127.0.0.1:${port}/api/v1`

  hub.receive(guiInstruct('r-guard-bob', 'bob work', 'bob'))
  await hub.drain()
  const ticketId = hub.tickets()[0]!.id

  // 1) Full-scope user cannot mutate snooze via HTTP GET (including empty-string query values)
  for (const query of [
    `targetKind=ticket&targetId=${encodeURIComponent(ticketId)}&snoozedUntil=${now + 3_600_000}`,
    `targetKind=ticket&targetId=${encodeURIComponent(ticketId)}&clear=true`,
    'targetId=',
    'snoozedUntil=',
    'clear=',
  ]) {
    const res = await fetch(`${apiUrl}/snooze?${query}`, {
      method: 'GET',
      headers: { authorization: `Bearer ${aliceToken}` },
    })
    assert.equal(res.status, 405, `expected 405 for GET /snooze?${query}, got ${res.status}`)
  }
  assert.equal(hub.ticket(ticketId)?.snoozedUntil, undefined)

  // 2) readonly_debug user can list snoozes via GET /api/v1/snooze and GET /api/v1/snooze?targetKind=ticket
  const roListRes = await fetch(`${apiUrl}/snooze`, {
    method: 'GET',
    headers: { authorization: `Bearer ${readonlyToken}` },
  })
  assert.equal(roListRes.status, 200)
  assert.deepEqual(((await roListRes.json()) as { items: unknown[] }).items, [])

  const roFilteredListRes = await fetch(`${apiUrl}/snooze?targetKind=ticket`, {
    method: 'GET',
    headers: { authorization: `Bearer ${readonlyToken}` },
  })
  assert.equal(roFilteredListRes.status, 200)

  // 3) readonly_debug user is rejected on GET, POST, and WS snooze mutations (including non-existent IDs)
  const roGetMutate = await fetch(
    `${apiUrl}/snooze?targetKind=ticket&targetId=${encodeURIComponent(ticketId)}&snoozedUntil=${now + 3_600_000}`,
    { method: 'GET', headers: { authorization: `Bearer ${readonlyToken}` } },
  )
  assert.ok(
    roGetMutate.status === 403 || roGetMutate.status === 405,
    `expected 403 or 405, got ${roGetMutate.status}`,
  )

  const roPostSet = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${readonlyToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      targetKind: 'ticket',
      targetId: ticketId,
      snoozedUntil: now + 3_600_000,
    }),
  })
  assert.equal(roPostSet.status, 403)

  const roPostClear = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${readonlyToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: ticketId, clear: true }),
  })
  assert.equal(roPostClear.status, 403)

  // Must return 403 (not 404) for non-existent target IDs so readonly_debug cannot probe IDs
  const roPostProbe = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${readonlyToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      targetKind: 'ticket',
      targetId: 'T-nonexistent',
      snoozedUntil: now + 3_600_000,
    }),
  })
  assert.equal(roPostProbe.status, 403)

  const roWs = new WebSocket(
    `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(readonlyToken)}`,
  )
  openSockets.push(roWs)
  await new Promise<void>((r, j) => {
    roWs.onopen = () => r()
    roWs.onerror = j
  })

  const roRpc = (id: string, op: string, body: unknown = {}) =>
    new Promise<any>((resolve) => {
      const onMsg = (ev: MessageEvent) => {
        const msg = JSON.parse(String(ev.data))
        if (msg.id === id) {
          roWs.removeEventListener('message', onMsg)
          resolve(msg)
        }
      }
      roWs.addEventListener('message', onMsg)
      roWs.send(JSON.stringify({ id, op, body }))
    })

  const roWsList = await roRpc('ro-list', 'snooze', { targetKind: 'ticket' })
  assert.equal(roWsList.ok, true)

  const roWsSet = await roRpc('ro-set', 'snooze', {
    targetKind: 'ticket',
    targetId: ticketId,
    snoozedUntil: now + 3_600_000,
  })
  assert.equal(roWsSet.ok, false)
  assert.equal(roWsSet.status, 403)

  const roWsClear = await roRpc('ro-clear', 'snooze', {
    targetKind: 'ticket',
    targetId: ticketId,
    clear: true,
  })
  assert.equal(roWsClear.ok, false)
  assert.equal(roWsClear.status, 403)

  assert.equal(hub.ticket(ticketId)?.snoozedUntil, undefined)

  // 4) Full-scope POST and WebSocket mutations still succeed
  const until = now + 3_600_000
  const postOk = await fetch(`${apiUrl}/snooze`, {
    method: 'POST',
    headers: { authorization: `Bearer ${aliceToken}`, 'content-type': 'application/json' },
    body: JSON.stringify({ targetKind: 'ticket', targetId: ticketId, snoozedUntil: until }),
  })
  assert.equal(postOk.status, 200)
  assert.equal(hub.ticket(ticketId)?.snoozedUntil, until)

  // GET clear is still blocked with 405 and leaves snooze intact
  const getClearBlocked = await fetch(
    `${apiUrl}/snooze?targetKind=ticket&targetId=${encodeURIComponent(ticketId)}&clear=true`,
    { method: 'GET', headers: { authorization: `Bearer ${aliceToken}` } },
  )
  assert.equal(getClearBlocked.status, 405)
  assert.equal(hub.ticket(ticketId)?.snoozedUntil, until)

  // Full-scope WebSocket clear succeeds
  const fullWs = new WebSocket(
    `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(aliceToken)}`,
  )
  openSockets.push(fullWs)
  await new Promise<void>((r, j) => {
    fullWs.onopen = () => r()
    fullWs.onerror = j
  })

  const fullWsClear = await new Promise<any>((resolve) => {
    const onMsg = (ev: MessageEvent) => {
      const msg = JSON.parse(String(ev.data))
      if (msg.id === 'full-clear') {
        fullWs.removeEventListener('message', onMsg)
        resolve(msg)
      }
    }
    fullWs.addEventListener('message', onMsg)
    fullWs.send(
      JSON.stringify({
        id: 'full-clear',
        op: 'snooze',
        body: { targetKind: 'ticket', targetId: ticketId, clear: true },
      }),
    )
  })
  assert.equal(fullWsClear.ok, true)
  assert.equal(hub.ticket(ticketId)?.snoozedUntil, undefined)
})
