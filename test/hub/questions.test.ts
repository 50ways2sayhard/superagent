import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { mkdtempSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import {
  ScriptedPlanSessions,
  type PlanCardEvent,
  type PlanContextPayload,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { RoleConfig } from '../../src/config/defaults.ts'
import { DatabaseSync } from 'node:sqlite'
import {
  formatQuestionPlainText,
  normalizeQuestionContext,
  normalizeQuestionItems,
  normalizeRelatedTicketIds,
} from '../../src/hub/orchestration/questions.ts'
import {
  MAX_QUESTION_CONTEXT_CHARS,
  MAX_QUESTION_RELATED_TICKETS,
} from '../../src/protocol/questions.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'

const PROFILES: ProfileInfo[] = [
  {
    id: 'w-coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high', 'coder.small'],
    capabilities: ['tools:write'],
  },
]

const ROLES: RoleConfig[] = [
  {
    name: 'coder',
    collaboration: 'solo',
    prompt: 'You are coder.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-4-5' },
    workers: ['w-coder'],
  },
]

class ScriptedRoleSessions implements RoleSessions {
  private engine?: RoleEngine
  private onCard: (engine: RoleEngine, card: RoleCard) => void
  constructor(onCard: (engine: RoleEngine, card: RoleCard) => void) {
    this.onCard = onCard
  }
  bind(engine: RoleEngine) {
    this.engine = engine
  }
  async send(card: RoleCard) {
    this.engine!.sessionStarted?.(card.ticketId, card.role, card)
    this.onCard(this.engine!, card)
    this.engine!.sessionEnded?.(card.ticketId, card.role, card)
  }
}

class BoundRouterSession implements MainSession {
  private engine?: SessionEngine
  private onCandidate: (engine: SessionEngine, cand: Candidate) => Route | void
  constructor(onCandidate: (engine: SessionEngine, cand: Candidate) => Route | void) {
    this.onCandidate = onCandidate
  }
  bind(engine: SessionEngine) {
    this.engine = engine
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    const out: Route[] = []
    for (const c of candidates) {
      const r = this.onCandidate(this.engine!, c)
      if (r) out.push(r)
    }
    return out
  }
}

async function startApi(hub: ReturnType<typeof openHub>) {
  const api = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => api.clientApi(req, res))
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/api/v1`
  const req = async (
    method: 'GET' | 'POST',
    op: string,
    token: string,
    payload?: Record<string, unknown>,
  ) => {
    const url =
      method === 'GET' && payload
        ? `${baseUrl}/${op}?${new URLSearchParams(Object.entries(payload).map(([k, v]) => [k, String(v)]))}`
        : `${baseUrl}/${op}`
    const res = await fetch(url, {
      method,
      headers: {
        authorization: `Bearer ${token}`,
        ...(method === 'POST' ? { 'content-type': 'application/json' } : {}),
      },
      ...(method === 'POST' ? { body: JSON.stringify(payload ?? {}) } : {}),
    })
    return { status: res.status, data: (await res.json()) as any }
  }
  return { srv, req }
}

test('normalizeQuestionItems enforces 1..5 cap and normalizes options', () => {
  assert.equal(normalizeQuestionItems([]).ok, false)
  assert.equal(
    normalizeQuestionItems([
      { prompt: 'Q1' },
      { prompt: 'Q2' },
      { prompt: 'Q3' },
      { prompt: 'Q4' },
      { prompt: 'Q5' },
      { prompt: 'Q6' },
    ]).ok,
    false,
  )
  const ok = normalizeQuestionItems([
    {
      prompt: '  Pick scopes  ',
      multiSelect: true,
      options: [
        { key: ' A ', label: ' API ', description: ' HTTP routes ' },
        { key: 'A', label: 'dup' },
        { key: '   ' },
        { key: 'B' },
      ],
    },
    { prompt: 'Any extra notes?' },
  ])
  assert.equal(ok.ok, true)
  if (ok.ok) {
    assert.equal(ok.items.length, 2)
    assert.equal(ok.items[0]!.id, 'q1')
    assert.equal(ok.items[0]!.multiSelect, true)
    assert.deepEqual(ok.items[0]!.options, [
      { key: 'A', label: 'API', description: 'HTTP routes' },
      { key: 'B' },
    ])
    assert.equal(ok.items[1]!.id, 'q2')
    assert.equal(ok.items[1]!.options, undefined)
  }
})

test('Router ask_user_question settles in-place and wakes Router with answeredQuestion in evalContext (no person bubble)', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-q-router-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let askedQuestionId = ''
  let answeredEvalCtx: any
  const router = new BoundRouterSession((engine, cand) => {
    const ctx = engine.evalContext(cand.triggerId)
    assert.ok(!('error' in ctx))
    if (ctx.answeredQuestion) {
      answeredEvalCtx = ctx.answeredQuestion
      engine.reply(ctx.threadId, '收到你的选择，开始处理。')
      engine.route([{ triggerId: cand.triggerId, decision: 'direct', note: 'answered_done' }])
      return { triggerId: cand.triggerId, decision: 'direct', note: 'answered_done' }
    }
    const res = engine.askUserQuestion!({
      triggerId: cand.triggerId,
      title: '确认发布策略',
      questions: [
        {
          id: 'env',
          prompt: '发布到哪些环境？',
          multiSelect: true,
          options: [
            { key: 'staging', label: '预发环境' },
            { key: 'prod', label: '生产环境' },
          ],
        },
        {
          id: 'note',
          prompt: '是否需要灰度说明？',
        },
      ],
    })
    assert.equal(res.ok, true)
    if (res.ok) askedQuestionId = res.questionId
    engine.route([{ triggerId: cand.triggerId, decision: 'direct', note: 'asked_question' }])
    return { triggerId: cand.triggerId, decision: 'direct', note: 'asked_question' }
  })

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: router,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const aliceToken = hub.users.add('alice', { admin: true })
  const bobToken = hub.users.add('bob', { admin: false })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const sent = await req('POST', 'instruct', aliceToken, {
    text: '帮我发布一下',
    requestId: 'q-router-1',
  })
  assert.equal(sent.status, 200)
  await hub.drain()
  assert.ok(askedQuestionId)

  const before = await req('GET', 'conversation', aliceToken, { to: 'main' })
  assert.equal(before.status, 200)
  const qRow = before.data.items.find((i: any) => i.questionCard?.questionId === askedQuestionId)
  assert.ok(qRow)
  assert.equal(qRow.questionCard.status, 'pending')
  const personBefore = before.data.items.filter((i: any) => i.speaker === 'person').length

  // Non-owner non-admin is rejected with 403.
  const forbidden = await req('POST', 'questions/answer', bobToken, {
    questionId: askedQuestionId,
    answers: [{ questionId: 'env', selectedKeys: ['staging'] }],
  })
  assert.equal(forbidden.status, 403)

  // Invalid option key is rejected with 400.
  const badKey = await req('POST', 'questions/answer', aliceToken, {
    questionId: askedQuestionId,
    answers: [{ questionId: 'env', selectedKeys: ['nonexistent'] }],
  })
  assert.equal(badKey.status, 400)

  // Valid multi-select + free-text answer succeeds.
  const ans = await req('POST', 'questions/answer', aliceToken, {
    questionId: askedQuestionId,
    answers: [
      { questionId: 'env', selectedKeys: ['staging', 'prod'] },
      { questionId: 'note', text: '先 10% 流量观察' },
    ],
  })
  assert.equal(ans.status, 200)
  assert.equal(ans.data.question.status, 'answered')
  await hub.drain()

  // Answering a second time returns 409.
  const again = await req('POST', 'questions/answer', aliceToken, {
    questionId: askedQuestionId,
    answers: [{ questionId: 'env', selectedKeys: ['staging'] }],
  })
  assert.equal(again.status, 409)

  assert.ok(answeredEvalCtx, 'Router must receive answeredQuestion in evalContext')
  assert.equal(answeredEvalCtx.questionId, askedQuestionId)
  assert.deepEqual(answeredEvalCtx.answers, [
    { questionId: 'env', selectedKeys: ['staging', 'prod'] },
    { questionId: 'note', text: '先 10% 流量观察' },
  ])

  const after = await req('GET', 'conversation', aliceToken, { to: 'main' })
  assert.equal(after.data.items.filter((i: any) => i.speaker === 'person').length, personBefore)
  const settled = after.data.items.find((i: any) => i.questionCard?.questionId === askedQuestionId)
  assert.equal(settled.questionCard.status, 'answered')
})

test('PlanSession ask_user_question mirrors to main + plan:<id>, settles both in-place, and wakes with trigger.questionAnswer', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-q-plan-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let questionId = ''
  let wokeWithAnswer: PlanContextPayload['trigger'] | undefined
  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !questionId) {
      const res = engine.askUserQuestion!(card.planId, {
        target: 'main',
        title: '架构选型',
        questions: [
          {
            id: 'db',
            prompt: '存储方案选哪个？',
            options: [
              { key: 'sqlite', label: 'SQLite' },
              { key: 'pg', label: 'Postgres' },
            ],
          },
        ],
      })
      assert.equal(res.ok, true)
      if (res.ok) {
        questionId = res.questionId
        assert.deepEqual(res.channels, [`plan:${card.planId}`, 'main'])
      }
      return
    }
    if (card.kind === 'question_answered') {
      const ctx = engine.planContext(card.planId)
      assert.ok(!('error' in ctx))
      wokeWithAnswer = ctx.trigger
      engine.notify(card.planId, {
        target: { kind: 'plan', planId: card.planId },
        kind: 'reply',
        text: '已按 SQLite 推进。',
      })
    }
  })

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: new BoundRouterSession((_e, c) => ({
      triggerId: c.triggerId,
      decision: 'ignore',
      note: 'unused',
    })),
    planSessions,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Question Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
  })
  assert.equal(created.status, 200)
  const planId = created.data.plan.id as number

  const msg = await req('POST', 'plans/message', token, {
    planId,
    text: '帮我确认一下存储方案',
    requestId: 'p-msg-1',
  })
  assert.equal(msg.status, 200)
  await hub.drain()
  assert.ok(questionId)

  const mainBefore = await req('GET', 'conversation', token, { to: 'main' })
  const planBefore = await req('GET', 'conversation', token, { to: `plan:${planId}` })
  assert.ok(
    mainBefore.data.items.some(
      (i: any) => i.questionCard?.questionId === questionId && i.questionCard?.status === 'pending',
    ),
  )
  assert.ok(
    planBefore.data.items.some(
      (i: any) => i.questionCard?.questionId === questionId && i.questionCard?.status === 'pending',
    ),
  )
  const planPersonBefore = planBefore.data.items.filter((i: any) => i.speaker === 'person').length
  const mainPersonBefore = mainBefore.data.items.filter((i: any) => i.speaker === 'person').length

  const ans = await req('POST', 'questions/answer', token, {
    questionId,
    answers: [{ questionId: 'db', selectedKeys: ['sqlite'] }],
  })
  assert.equal(ans.status, 200)
  await hub.drain()

  assert.equal(wokeWithAnswer?.card.kind, 'question_answered')
  assert.equal(wokeWithAnswer?.questionAnswer?.questionId, questionId)
  assert.deepEqual(wokeWithAnswer?.questionAnswer?.answers, [
    { questionId: 'db', selectedKeys: ['sqlite'] },
  ])

  // Both main and plan:<id> hydrate to answered in-place, with ZERO new person bubbles.
  const mainAfter = await req('GET', 'conversation', token, { to: 'main' })
  const planAfter = await req('GET', 'conversation', token, { to: `plan:${planId}` })
  assert.equal(
    mainAfter.data.items.filter((i: any) => i.speaker === 'person').length,
    mainPersonBefore,
  )
  assert.equal(
    planAfter.data.items.filter((i: any) => i.speaker === 'person').length,
    planPersonBefore,
  )
  assert.equal(
    mainAfter.data.items.find((i: any) => i.questionCard?.questionId === questionId)?.questionCard
      .status,
    'answered',
  )
  assert.equal(
    planAfter.data.items.find((i: any) => i.questionCard?.questionId === questionId)?.questionCard
      .status,
    'answered',
  )
})

test('closing a ticket auto-dismisses pending questions and single-select rejects multiple keys', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-q-dismiss-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let ticketId = ''
  let questionId = ''
  const roleSessions = new ScriptedRoleSessions((engine, card) => {
    if (card.kind !== 'dispatch' || ticketId) return
    ticketId = card.ticketId
    const res = engine.askUserQuestion!(card.ticketId, card.role, {
      questions: [
        {
          id: 'single',
          prompt: '单选题',
          options: [
            { key: 'A', label: '选项 A' },
            { key: 'B', label: '选项 B' },
          ],
        },
      ],
    })
    assert.equal(res.ok, true)
    if (res.ok) questionId = res.questionId
  })

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: new BoundRouterSession((_e, c) => ({
      triggerId: c.triggerId,
      decision: 'accept',
      role: 'coder',
      note: 'work',
    })),
    roleSessions,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const sent = await req('POST', 'instruct', token, {
    text: '测试单选与关闭',
    requestId: 'q-close-1',
  })
  assert.equal(sent.status, 200)
  await hub.drain()
  assert.ok(ticketId && questionId)
  assert.equal(hub.ticket(ticketId)?.phase, 'person/answer')
  assert.equal(hub.ticket(ticketId)?.statusReason, 'pending_question')

  // Rejects selecting 2 keys on a single-select question.
  const multiOnSingle = await req('POST', 'questions/answer', token, {
    questionId,
    answers: [{ questionId: 'single', selectedKeys: ['A', 'B'] }],
  })
  assert.equal(multiOnSingle.status, 400)

  // Closing the ticket dismisses the pending question.
  const closed = await req('POST', 'close', token, { ticketId, reason: 'done' })
  assert.equal(closed.status, 200)
  const conv = await req('GET', 'conversation', token, { to: 'main' })
  const row = conv.data.items.find((i: any) => i.questionCard?.questionId === questionId)
  assert.equal(row?.questionCard?.status, 'dismissed')
})

const AGENT_QUESTION = {
  title: '拆分计划',
  questions: [
    {
      id: 'split',
      prompt: '要不要拆成两个计划？',
      options: [
        { key: 'yes', label: '拆' },
        { key: 'no', label: '不拆' },
      ],
    },
  ],
}

test('PlanSession ask_agent_question wakes the Router, whose answer wakes the PlanSession and is recorded at the end of the plan document', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-aq-answer-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let questionId = ''
  let wokeWith: PlanContextPayload['trigger'] | undefined
  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !questionId) {
      const res = engine.askAgentQuestion!(card.planId, AGENT_QUESTION)
      assert.equal(res.ok, true)
      if (res.ok) questionId = res.questionId
      return
    }
    if (card.kind === 'question_answered') {
      const ctx = engine.planContext(card.planId)
      assert.ok(!('error' in ctx))
      wokeWith = ctx.trigger
      engine.notify(card.planId, {
        target: { kind: 'plan', planId: card.planId },
        kind: 'reply',
        text: '已按不拆推进。',
      })
    }
  })
  let agentQuestionCtx: any
  const router = new BoundRouterSession((engine, cand) => {
    const ctx = engine.evalContext(cand.triggerId)
    assert.ok(!('error' in ctx))
    if (!ctx.agentQuestion) return { triggerId: cand.triggerId, decision: 'ignore', note: 'unused' }
    agentQuestionCtx = ctx.agentQuestion
    const wrongTurn = engine.answerAgentQuestion!({
      triggerId: 'some-other-trigger',
      questionId: ctx.agentQuestion.questionId,
      answers: [{ questionId: 'split', selectedKeys: ['yes'] }],
    })
    assert.equal(wrongTurn.ok, false)
    const badKey = engine.answerAgentQuestion!({
      triggerId: cand.triggerId,
      questionId: ctx.agentQuestion.questionId,
      answers: [{ questionId: 'split', selectedKeys: ['maybe'] }],
    })
    assert.equal(badKey.ok, false)
    // An agent question never becomes a Ticket, whatever the Router tries to route it as.
    const refused = engine.route([
      { triggerId: cand.triggerId, decision: 'accept', role: 'coder', note: 'x' },
    ])
    assert.equal(refused.rejected.length, 1)
    const res = engine.answerAgentQuestion!({
      triggerId: cand.triggerId,
      questionId: ctx.agentQuestion.questionId,
      answers: [{ questionId: 'split', selectedKeys: ['no'] }],
    })
    assert.equal(res.ok, true)
    const routed = engine.route([
      { triggerId: cand.triggerId, decision: 'direct', note: 'agent_question' },
    ])
    assert.deepEqual(routed.rejected, [])
    return { triggerId: cand.triggerId, decision: 'direct', note: 'agent_question' }
  })

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: router,
    planSessions,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Agent Question Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
  })
  assert.equal(created.status, 200)
  const planId = created.data.plan.id as number
  const msg = await req('POST', 'plans/message', token, {
    planId,
    text: '这个计划要不要拆？',
    requestId: 'aq-msg-1',
  })
  assert.equal(msg.status, 200)
  await hub.drain()
  assert.ok(questionId)

  assert.equal(agentQuestionCtx.questionId, questionId)
  assert.equal(agentQuestionCtx.planId, planId)
  assert.equal(agentQuestionCtx.questions[0].prompt, '要不要拆成两个计划？')

  const planConv = await req('GET', 'conversation', token, { to: `plan:${planId}` })
  const row = planConv.data.items.find((i: any) => i.questionCard?.questionId === questionId)
  assert.ok(row, 'the plan channel shows the question card')
  assert.equal(row.questionCard.targetKind, 'router')
  assert.equal(row.questionCard.status, 'answered')
  assert.deepEqual(row.questionCard.answers, [{ questionId: 'split', selectedKeys: ['no'] }])
  const mainConv = await req('GET', 'conversation', token, { to: 'main' })
  assert.equal(
    mainConv.data.items.some((i: any) => i.questionCard?.questionId === questionId),
    false,
    'agent Q&A stays out of main',
  )
  const tickets = await req('GET', 'tickets', token, {})
  assert.equal(tickets.data.tickets.length, 0, 'an agent question never opens a Ticket')

  assert.equal(wokeWith?.card.kind, 'question_answered')
  assert.equal(wokeWith?.questionAnswer?.questionId, questionId)
  assert.deepEqual(wokeWith?.questionAnswer?.answers, [
    { questionId: 'split', selectedKeys: ['no'] },
  ])
  assert.equal(wokeWith?.questionAnswer?.declined, undefined)

  const detail = await req('GET', 'plans/detail', token, { planId })
  assert.equal(detail.data.plan.version, 1, 'a decision record is not a plan change')
  const body = detail.data.plan.bodyMarkdown as string
  assert.ok(body.startsWith('# Plan'))
  assert.match(body, /## 决策记录\n\n- \d{4}-\d{2}-\d{2}T[^\n]*· Router · 拆分计划 → no：不拆\n$/)

  // The person is not the answerer of a Router-addressed question.
  const byPerson = await req('POST', 'questions/answer', token, {
    questionId,
    answers: [{ questionId: 'split', selectedKeys: ['yes'] }],
  })
  assert.equal(byPerson.status, 403)
})

test('a Router decline wakes the PlanSession with the reason, and the same question cannot be asked again', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-aq-decline-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let questionId = ''
  let wokeWith: PlanContextPayload['trigger'] | undefined
  let reask: { ok: boolean; error?: string } | undefined
  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !questionId) {
      const res = engine.askAgentQuestion!(card.planId, AGENT_QUESTION)
      assert.equal(res.ok, true)
      if (res.ok) questionId = res.questionId
      return
    }
    if (card.kind === 'question_answered') {
      const ctx = engine.planContext(card.planId)
      assert.ok(!('error' in ctx))
      wokeWith = ctx.trigger
      const again = engine.askAgentQuestion!(card.planId, AGENT_QUESTION)
      reask = again.ok ? { ok: true } : { ok: false, error: again.error }
    }
  })
  const router = new BoundRouterSession((engine, cand) => {
    const ctx = engine.evalContext(cand.triggerId)
    assert.ok(!('error' in ctx))
    if (!ctx.agentQuestion) return { triggerId: cand.triggerId, decision: 'ignore', note: 'unused' }
    const res = engine.declineAgentQuestion!({
      triggerId: cand.triggerId,
      questionId: ctx.agentQuestion.questionId,
      reason: '这个要人来拍板',
    })
    assert.equal(res.ok, true)
    return { triggerId: cand.triggerId, decision: 'direct', note: 'agent_question' }
  })

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: router,
    planSessions,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Decline Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
  })
  const planId = created.data.plan.id as number
  await req('POST', 'plans/message', token, {
    planId,
    text: '这个计划要不要拆？',
    requestId: 'aq-msg-2',
  })
  await hub.drain()
  assert.ok(questionId)

  assert.equal(wokeWith?.card.kind, 'question_answered')
  assert.equal(wokeWith?.questionAnswer?.declined, true)
  assert.equal(wokeWith?.questionAnswer?.reason, '这个要人来拍板')
  assert.deepEqual(wokeWith?.questionAnswer?.answers, [])
  assert.equal(reask?.ok, false)
  assert.match(reask?.error ?? '', /declined/)

  const planConv = await req('GET', 'conversation', token, { to: `plan:${planId}` })
  const row = planConv.data.items.find((i: any) => i.questionCard?.questionId === questionId)
  assert.equal(row?.questionCard.status, 'declined')
  assert.equal(row?.questionCard.declineReason, '这个要人来拍板')
  const detail = await req('GET', 'plans/detail', token, { planId })
  assert.match(
    detail.data.plan.bodyMarkdown as string,
    /· Router · 拆分计划 → 拒答：这个要人来拍板\n$/,
  )
})

test('a Router turn that never answers declines the question for it instead of leaving the PlanSession waiting', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-aq-unanswered-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let questionId = ''
  let wokeWith: PlanContextPayload['trigger'] | undefined
  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !questionId) {
      const res = engine.askAgentQuestion!(card.planId, AGENT_QUESTION)
      assert.equal(res.ok, true)
      if (res.ok) questionId = res.questionId
      return
    }
    if (card.kind === 'question_answered') {
      const ctx = engine.planContext(card.planId)
      assert.ok(!('error' in ctx))
      wokeWith = ctx.trigger
    }
  })
  // Answers nothing and tries to ignore the card: neither opens a Ticket nor leaves it open.
  const router = new BoundRouterSession((_engine, cand) => ({
    triggerId: cand.triggerId,
    decision: 'ignore',
    note: 'ignored_from_card',
  }))

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: router,
    planSessions,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Unanswered Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
  })
  const planId = created.data.plan.id as number
  await req('POST', 'plans/message', token, {
    planId,
    text: '这个计划要不要拆？',
    requestId: 'aq-msg-3',
  })
  await hub.drain()
  assert.ok(questionId)

  assert.equal(wokeWith?.questionAnswer?.declined, true)
  assert.equal(wokeWith?.questionAnswer?.reason, 'Router 未作答')
  const tickets = await req('GET', 'tickets', token, {})
  assert.equal(tickets.data.tickets.length, 0)
})

test('a Router turn that fails declines the question and wakes the PlanSession', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-aq-failed-'))
  const projectRoot = mkdtempSync(join(tmpdir(), 'sa-aq-failed-project-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let questionId = ''
  let wokeWith: PlanContextPayload['trigger'] | undefined
  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !questionId) {
      const res = engine.askAgentQuestion!(card.planId, AGENT_QUESTION)
      assert.equal(res.ok, true)
      if (res.ok) questionId = res.questionId
      return
    }
    if (card.kind === 'question_answered') {
      const ctx = engine.planContext(card.planId)
      assert.ok(!('error' in ctx))
      wokeWith = ctx.trigger
    }
  })
  const failingRouter: MainSession = {
    async route() {
      throw Object.assign(new Error('router session crashed'), { transient: false })
    },
  }

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: failingRouter,
    planSessions,
    executor: runner,
    roles: ROLES,
    projects: [{ name: 'demo', kind: 'local', path: projectRoot }],
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Failed Router Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
    project: 'demo',
    syncToProjectFile: true,
  })
  const planId = created.data.plan.id as number
  await req('POST', 'plans/message', token, {
    planId,
    text: '这个计划要不要拆？',
    requestId: 'aq-msg-4',
  })
  await hub.drain()
  assert.ok(questionId)

  assert.equal(wokeWith?.questionAnswer?.declined, true)
  assert.match(wokeWith?.questionAnswer?.reason ?? '', /主会话回合失败（意图评估失败）/)
  const planConv = await req('GET', 'conversation', token, { to: `plan:${planId}` })
  assert.equal(
    planConv.data.items.find((i: any) => i.questionCard?.questionId === questionId)?.questionCard
      .status,
    'declined',
  )
  // The decline is recorded in the mirrored Plan file too, written after the give-up tx commits.
  const mirrored = join(projectRoot, '.superagent', 'plans', `${created.data.plan.slug}.md`)
  assert.match(readFileSync(mirrored, 'utf8'), /拒答：主会话回合失败（意图评估失败）/)
})

test('cancelling the Plan closes its open Router question, and the late Router turn answers nothing', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-aq-cancel-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let questionId = ''
  let woke = false
  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !questionId) {
      const res = engine.askAgentQuestion!(card.planId, AGENT_QUESTION)
      assert.equal(res.ok, true)
      if (res.ok) questionId = res.questionId
      return
    }
    if (card.kind === 'question_answered') woke = true
  })
  let release!: () => void
  const gate = new Promise<void>((r) => {
    release = r
  })
  // Released even when an assertion fails first, so a red run cannot leave the drain loop
  // waiting on the held Router forever.
  t.after(() => release())
  let entered!: () => void
  const routerEntered = new Promise<void>((r) => {
    entered = r
  })
  const holdingRouter: MainSession = {
    async route() {
      entered()
      await gate
      return []
    },
  }

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: holdingRouter,
    planSessions,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Cancelled Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
  })
  const planId = created.data.plan.id as number
  await req('POST', 'plans/message', token, {
    planId,
    text: '这个计划要不要拆？',
    requestId: 'aq-msg-5',
  })
  const draining = hub.drain()
  await Promise.race([
    routerEntered,
    new Promise<never>((_, reject) =>
      setTimeout(() => reject(new Error('the Router was never asked to answer')), 5_000),
    ),
  ])
  assert.ok(questionId)
  const pending = await req('GET', 'questions', token, { status: 'pending', planId })
  assert.equal(pending.data.questions.length, 1)
  // The person is not the answerer of a Router-addressed question, and cannot close it
  // behind the Router's back: the PlanSession is waiting to be woken.
  const answeredByPerson = await req('POST', 'questions/answer', token, {
    questionId,
    answers: [{ questionId: 'split', selectedKeys: ['no'] }],
  })
  assert.equal(answeredByPerson.status, 403)
  const dismissedByPerson = await req('POST', 'questions/dismiss', token, { questionId })
  assert.equal(dismissedByPerson.status, 403)

  const cancelled = await req('POST', 'plans/cancel', token, { planId, reason: '不需要了' })
  assert.equal(cancelled.status, 200)
  release()
  await draining

  const planConv = await req('GET', 'conversation', token, { to: `plan:${planId}` })
  assert.equal(
    planConv.data.items.find((i: any) => i.questionCard?.questionId === questionId)?.questionCard
      .status,
    'dismissed',
  )
  assert.equal(woke, false, 'a closed question does not wake the PlanSession')
})

test('a Router turn that never answers still records the decline in a mirrored Plan file', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-aq-export-'))
  const projectRoot = mkdtempSync(join(tmpdir(), 'sa-aq-project-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let questionId = ''
  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind === 'human_message' && !questionId) {
      const res = engine.askAgentQuestion!(card.planId, AGENT_QUESTION)
      assert.equal(res.ok, true)
      if (res.ok) questionId = res.questionId
    }
  })
  const router = new BoundRouterSession((_engine, cand) => ({
    triggerId: cand.triggerId,
    decision: 'direct',
    note: 'agent_question',
  }))

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession: router,
    planSessions,
    executor: runner,
    roles: ROLES,
    projects: [{ name: 'demo', kind: 'local', path: projectRoot }],
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Mirrored Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
    project: 'demo',
    syncToProjectFile: true,
  })
  assert.equal(created.status, 200)
  const planId = created.data.plan.id as number
  const mirrored = join(projectRoot, '.superagent', 'plans', `${created.data.plan.slug}.md`)
  assert.ok(readFileSync(mirrored, 'utf8').includes('# Plan'))

  await req('POST', 'plans/message', token, {
    planId,
    text: '这个计划要不要拆？',
    requestId: 'aq-msg-6',
  })
  await hub.drain()
  assert.ok(questionId)
  assert.match(readFileSync(mirrored, 'utf8'), /拒答：Router 未作答/)
})

test('normalizeQuestionContext and normalizeRelatedTicketIds enforce bounds, dedupe, and preserve Markdown', () => {
  assert.equal(normalizeQuestionContext(undefined), undefined)
  assert.equal(normalizeQuestionContext('   \n  '), undefined)
  assert.equal(normalizeQuestionContext('  # Title\n\n- A\n- B  '), '# Title\n\n- A\n- B')
  assert.equal(
    normalizeQuestionContext('x'.repeat(MAX_QUESTION_CONTEXT_CHARS + 50))?.length,
    MAX_QUESTION_CONTEXT_CHARS,
  )

  assert.equal(normalizeRelatedTicketIds(undefined), undefined)
  assert.equal(normalizeRelatedTicketIds(['  ', 'T-self'], 'T-self'), undefined)
  assert.deepEqual(
    normalizeRelatedTicketIds([' T-1 ', 'T-self', 'T-1', 'T-2', 'T-3', 'T-4'], 'T-self'),
    ['T-1', 'T-2', 'T-3'].slice(0, MAX_QUESTION_RELATED_TICKETS),
  )
})

test('question context and relatedTicketIds persist across conversation/questions APIs without leaking into journal, and reach Router agentQuestion', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-q-context-'))
  const dbPath = tempDbPath()
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  const secretMarker = 'UNIQUE_CONTEXT_BODY_DO_NOT_JOURNAL_9481'
  const contextMd = `## 方案对比\n\n- **背景**: ${secretMarker}\n- **风险**: 需要确认回退策略`
  let humanQId = ''
  let agentQId = ''
  let routerSawContext: string | undefined

  const planSessions = new ScriptedPlanSessions((engine, card: PlanCardEvent) => {
    if (card.kind !== 'human_message') return
    if (!humanQId) {
      const res = engine.askUserQuestion!(card.planId, {
        target: 'main',
        title: '桥接方案确认',
        context: contextMd,
        relatedTicketIds: ['T-rel-1', 'T-rel-2', 'T-rel-1'],
        questions: [{ id: 'go', prompt: '是否开工？', options: [{ key: 'yes', label: '开工' }] }],
      })
      assert.equal(res.ok, true)
      if (res.ok) humanQId = res.questionId
      return
    }
    if (!agentQId) {
      const res = engine.askAgentQuestion!(card.planId, {
        title: '归属确认',
        context: `Router 背景: ${secretMarker}`,
        questions: [{ id: 'split', prompt: '要拆分吗？', options: [{ key: 'no', label: '不拆' }] }],
      })
      assert.equal(res.ok, true)
      if (res.ok) agentQId = res.questionId
    }
  })

  const router = new BoundRouterSession((engine, cand) => {
    const ctx = engine.evalContext(cand.triggerId)
    if (!('error' in ctx) && ctx.agentQuestion) {
      routerSawContext = ctx.agentQuestion.context
      engine.answerAgentQuestion!({
        triggerId: cand.triggerId,
        questionId: ctx.agentQuestion.questionId,
        answers: [{ questionId: 'split', selectedKeys: ['no'] }],
      })
      return { triggerId: cand.triggerId, decision: 'direct', note: 'agent_question' }
    }
    return { triggerId: cand.triggerId, decision: 'ignore', note: 'unused' }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: router,
    planSessions,
    executor: runner,
    roles: ROLES,
  })
  t.after(() => hub.close())
  const token = hub.users.add('alice', { admin: true })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  const created = await req('POST', 'plans/create', token, {
    title: 'Context Plan',
    summary: 'Plan summary',
    bodyMarkdown: '# Plan',
  })
  assert.equal(created.status, 200)
  const planId = created.data.plan.id as number

  await req('POST', 'plans/message', token, { planId, text: '触发人问答', requestId: 'ctx-msg-1' })
  await hub.drain()
  assert.ok(humanQId)

  const mainConv = await req('GET', 'conversation', token, { to: 'main' })
  const mainCard = mainConv.data.items.find(
    (i: any) => i.questionCard?.questionId === humanQId,
  )?.questionCard
  assert.equal(mainCard?.context, contextMd)
  assert.deepEqual(mainCard?.relatedTicketIds, ['T-rel-1', 'T-rel-2'])

  const qList = await req('GET', 'questions', token, { status: 'pending', planId })
  const listed = qList.data.questions.find((q: any) => q.questionId === humanQId)
  assert.equal(listed?.context, contextMd)
  assert.deepEqual(listed?.relatedTicketIds, ['T-rel-1', 'T-rel-2'])

  const plain = formatQuestionPlainText(listed)
  assert.match(plain, /^\*\*桥接方案确认\*\*\n\n## 方案对比/)
  assert.ok(plain.indexOf(secretMarker) < plain.indexOf('是否开工？'))

  await req('POST', 'plans/message', token, {
    planId,
    text: '触发路由问答',
    requestId: 'ctx-msg-2',
  })
  await hub.drain()
  assert.ok(agentQId)
  assert.equal(routerSawContext, `Router 背景: ${secretMarker}`)

  const db = new DatabaseSync(dbPath)
  try {
    const leaked = db.prepare('SELECT 1 FROM journal WHERE data LIKE ?').all(`%${secretMarker}%`)
    assert.equal(leaked.length, 0, 'untrusted question context must never be written to journal')
  } finally {
    db.close()
  }
})

test('questions/answer remember enforces admin for global/project/role scopes and plan ownership for non-admins', async (t) => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-q-remember-authz-'))
  const projectRoot = mkdtempSync(join(tmpdir(), 'sa-q-remember-proj-'))
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  const askedByRequest: string[] = []
  const router = new BoundRouterSession((engine, cand) => {
    const ctx = engine.evalContext(cand.triggerId)
    assert.ok(!('error' in ctx))
    if (ctx.answeredQuestion) {
      engine.route([{ triggerId: cand.triggerId, decision: 'direct', note: 'answered_done' }])
      return { triggerId: cand.triggerId, decision: 'direct', note: 'answered_done' }
    }
    const res = engine.askUserQuestion!({
      triggerId: cand.triggerId,
      title: 'Authz remember test',
      questions: [{ id: 'q1', prompt: 'Pick a value' }],
    })
    assert.equal(res.ok, true)
    if (res.ok) askedByRequest.push(res.questionId)
    engine.route([{ triggerId: cand.triggerId, decision: 'direct', note: 'asked' }])
    return { triggerId: cand.triggerId, decision: 'direct', note: 'asked' }
  })

  const hub = openHub({
    dbPath: tempDbPath(),
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: router,
    executor: runner,
    roles: ROLES,
    projects: [{ name: 'demo', kind: 'local', path: projectRoot }],
  })
  t.after(() => hub.close())
  const aliceToken = hub.users.add('alice', { admin: true })
  const bobToken = hub.users.add('bob', { admin: false })
  const { srv, req } = await startApi(hub)
  t.after(() => srv.close())

  // Create one plan owned by admin alice and one plan owned by non-admin bob.
  const alicePlanRes = await req('POST', 'plans/create', aliceToken, {
    title: 'Alice Plan',
    summary: 'Admin owned plan',
    bodyMarkdown: '# Alice Plan',
    project: 'demo',
  })
  assert.equal(alicePlanRes.status, 200)
  const adminPlanId = alicePlanRes.data.plan.id as number

  const bobPlanRes = await req('POST', 'plans/create', bobToken, {
    title: 'Bob Plan',
    summary: 'Bob owned plan',
    bodyMarkdown: '# Bob Plan',
    project: 'demo',
  })
  assert.equal(bobPlanRes.status, 200)
  const bobPlanId = bobPlanRes.data.plan.id as number

  const askFor = async (token: string, requestId: string): Promise<string> => {
    const beforeLen = askedByRequest.length
    const sent = await req('POST', 'instruct', token, { text: `ask ${requestId}`, requestId })
    assert.equal(sent.status, 200)
    await hub.drain()
    assert.equal(askedByRequest.length, beforeLen + 1)
    return askedByRequest[askedByRequest.length - 1]!
  }

  // Baseline: non-admin bob is blocked on direct POST /api/v1/memories/save (HTTP 403).
  const directSave = await req('POST', 'memories/save', bobToken, {
    scopeKind: 'global',
    key: 'security.direct_save_blocked',
    abstract: 'should be blocked',
  })
  assert.equal(directSave.status, 403)

  // Non-admin bob asks a question (owned by bob).
  const bobQ1 = await askFor(bobToken, 'bob-authz-1')

  // Reject global, project, and role scopes for non-admin bob with 403.
  for (const remember of [
    { scopeKind: 'global', key: 'security.test_global_marker', abstract: 'marker-global' },
    {
      scopeKind: 'project',
      scopeId: 'demo',
      key: 'security.test_project_marker',
      abstract: 'marker-project',
    },
    {
      scopeKind: 'role',
      scopeId: 'coder',
      key: 'security.test_role_marker',
      abstract: 'marker-role',
    },
  ]) {
    const res = await req('POST', 'questions/answer', bobToken, {
      questionId: bobQ1,
      answers: [{ questionId: 'q1', text: 'marker-answer' }],
      remember,
    })
    assert.equal(res.status, 403)
    assert.match(res.data.error, /only an admin/)
  }

  // Reject plan scope targeting another user's plan (both numeric and plan:<id> forms) with 403.
  for (const targetScopeId of [String(adminPlanId), `plan:${adminPlanId}`]) {
    const res = await req('POST', 'questions/answer', bobToken, {
      questionId: bobQ1,
      answers: [{ questionId: 'q1', text: 'marker-admin-plan-answer' }],
      remember: {
        scopeKind: 'plan',
        scopeId: targetScopeId,
        key: 'security.test_admin_plan_marker',
        abstract: 'marker-admin-plan',
      },
    })
    assert.equal(res.status, 403)
  }

  // Reject non-existent plan ID with 403 (not 404) to avoid plan ID enumeration.
  const nonexistentPlan = await req('POST', 'questions/answer', bobToken, {
    questionId: bobQ1,
    answers: [{ questionId: 'q1', text: 'marker-missing-plan' }],
    remember: {
      scopeKind: 'plan',
      scopeId: '999999',
      key: 'security.test_missing_plan',
      abstract: 'marker-missing-plan',
    },
  })
  assert.equal(nonexistentPlan.status, 403)

  // Reject invalid / non-numeric / non-positive plan scopeId with 400.
  for (const badScopeId of ['not-a-plan', '0', '-1', 'plan:0']) {
    const res = await req('POST', 'questions/answer', bobToken, {
      questionId: bobQ1,
      answers: [{ questionId: 'q1', text: 'marker-bad-plan' }],
      remember: {
        scopeKind: 'plan',
        scopeId: badScopeId,
        key: 'security.test_bad_plan',
        abstract: 'marker-bad-plan',
      },
    })
    assert.equal(res.status, 400)
  }

  // Zero memories should have been persisted by any of the rejected attempts.
  assert.equal(hub.listMemories({}).length, 0)

  // Question must still be pending and answerable without remember.
  const pendingCheck = await req('GET', 'questions', bobToken, { status: 'pending' })
  assert.equal(
    pendingCheck.data.questions.some((q: any) => q.questionId === bobQ1),
    true,
  )
  const plainAns = await req('POST', 'questions/answer', bobToken, {
    questionId: bobQ1,
    answers: [{ questionId: 'q1', text: 'plain answer without remember' }],
  })
  assert.equal(plainAns.status, 200)
  assert.equal(plainAns.data.question.status, 'answered')
  assert.equal(hub.listMemories({}).length, 0)

  // Non-admin bob CAN remember to their own plan (numeric and plan:<id> formats).
  const bobQ2 = await askFor(bobToken, 'bob-authz-2')
  const bobOwnPlanAns = await req('POST', 'questions/answer', bobToken, {
    questionId: bobQ2,
    answers: [{ questionId: 'q1', text: 'bob own plan ruling' }],
    remember: {
      scopeKind: 'plan',
      scopeId: String(bobPlanId),
      key: 'plan.bob_choice',
      abstract: 'Bob own plan choice',
    },
  })
  assert.equal(bobOwnPlanAns.status, 200)
  assert.equal(bobOwnPlanAns.data.rememberedMemory?.scopeKind, 'plan')
  assert.equal(bobOwnPlanAns.data.rememberedMemory?.scopeId, String(bobPlanId))

  const bobQ3 = await askFor(bobToken, 'bob-authz-3')
  const bobOwnPlanPrefixed = await req('POST', 'questions/answer', bobToken, {
    questionId: bobQ3,
    answers: [{ questionId: 'q1', text: 'bob own plan ruling prefixed' }],
    remember: {
      scopeKind: 'plan',
      scopeId: `plan:${bobPlanId}`,
      key: 'plan.bob_prefixed_choice',
      abstract: 'Bob prefixed plan choice',
    },
  })
  assert.equal(bobOwnPlanPrefixed.status, 200)
  assert.equal(bobOwnPlanPrefixed.data.rememberedMemory?.scopeKind, 'plan')
  assert.equal(bobOwnPlanPrefixed.data.rememberedMemory?.scopeId, String(bobPlanId))

  // Admin alice retains full access across global, project, role, and any plan scope.
  for (const [idx, remember] of [
    { scopeKind: 'global', key: 'workflow.admin_global', abstract: 'Admin global rule' },
    {
      scopeKind: 'project',
      scopeId: 'demo',
      key: 'workflow.admin_project',
      abstract: 'Admin project rule',
    },
    {
      scopeKind: 'role',
      scopeId: 'coder',
      key: 'workflow.admin_role',
      abstract: 'Admin role rule',
    },
    {
      scopeKind: 'plan',
      scopeId: String(bobPlanId),
      key: 'plan.admin_on_bob_plan',
      abstract: 'Admin note on bob plan',
    },
  ].entries()) {
    const qId = await askFor(aliceToken, `alice-authz-${idx}`)
    const res = await req('POST', 'questions/answer', aliceToken, {
      questionId: qId,
      answers: [{ questionId: 'q1', text: `admin answer ${idx}` }],
      remember,
    })
    assert.equal(res.status, 200)
    assert.equal(res.data.rememberedMemory?.key, remember.key)
    assert.equal(res.data.rememberedMemory?.trust, 'confirmed')
  }
})
