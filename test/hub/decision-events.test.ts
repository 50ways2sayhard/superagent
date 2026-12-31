// Regression tests for post-commit SessionEngine.onDecision events replacing 50ms polling
// in PiMainSession.waitForCandidate.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync } from 'node:fs'
import { createServer, type ServerResponse } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { createModels, createProvider } from '@earendil-works/pi-ai/models'
import * as openaiCompletions from '@earendil-works/pi-ai/api/openai-completions'
import { openHub } from '../../src/hub/hub.ts'
import { recordTriggerDecision } from '../../src/hub/engine/context.ts'
import { onTxCommit, openStore, tx } from '../../src/hub/store/db.ts'
import { getLatestDecisionForTrigger } from '../../src/hub/repos/triggers.ts'
import { PiMainSession } from '../../src/adapters/sessions/main/pi.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import type {
  PlanCardEvent,
  PlanEngine,
  PlanSessions,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { defaultClientSources, ScriptedAgent, readyWithPr, tempDbPath } from '../support/fakes.ts'

function guiInstruct(requestId: string, text: string, login = 'alice'): GuiEvent {
  return {
    source: 'gui',
    kind: 'instruct',
    requestId,
    login,
    text,
  }
}

function createStubModels(baseUrl: string) {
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
  return models
}

function sendSseDelta(
  res: ServerResponse,
  id: string,
  delta: Record<string, unknown>,
  finishReason: string | null = null,
) {
  res.write(
    `data: ${JSON.stringify({
      id,
      object: 'chat.completion.chunk',
      created: 1,
      model: 'm1',
      choices: [{ index: 0, delta, finish_reason: finishReason }],
    })}\n\n`,
  )
}

test('PiMainSession.waitForCandidate wakes via onDecision with at most 1 decisionFor call during a multi-hundred-ms turn', async (t) => {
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
      const id = `chatcmpl-${callIdx}`
      res.writeHead(200, { 'content-type': 'text/event-stream' })
      if (lastMsg.role === 'user') {
        const text =
          typeof lastMsg.content === 'string' ? lastMsg.content : JSON.stringify(lastMsg.content)
        const m = text.match(/gui:instruct:[A-Za-z0-9_-]+/)
        const tid = m ? m[0] : 'gui:instruct:req-ev-1'
        // Delay 300ms before returning the route tool call (would trigger ~6 polls under 50ms setInterval).
        setTimeout(() => {
          sendSseDelta(res, id, {
            role: 'assistant',
            tool_calls: [
              {
                index: 0,
                id: `tc-route-${callIdx}`,
                type: 'function',
                function: {
                  name: 'route',
                  arguments: JSON.stringify({
                    decisions: [{ triggerId: tid, decision: 'direct', note: 'event_woken' }],
                  }),
                },
              },
            ],
          })
          sendSseDelta(res, id, {}, 'tool_calls')
          res.end('data: [DONE]\n\n')
        }, 300)
        return
      }
      sendSseDelta(res, id, { role: 'assistant', content: 'routed' })
      sendSseDelta(res, id, {}, 'stop')
      res.end('data: [DONE]\n\n')
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))

  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/v1`
  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-decision-events-'))
  const session = new PiMainSession({
    dir,
    models: createStubModels(baseUrl),
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
  })
  await session.open()

  const decisionForCounts = new Map<string, number>()
  let activeSubscriptions = 0
  let totalSubscriptions = 0
  const origBind = session.bind.bind(session)
  let boundEngine!: SessionEngine
  session.bind = (engine: SessionEngine) => {
    assert.equal(typeof engine.onDecision, 'function', 'Hub SessionEngine must provide onDecision')
    const wrapped: SessionEngine = {
      ...engine,
      decisionFor(triggerId: string) {
        decisionForCounts.set(triggerId, (decisionForCounts.get(triggerId) ?? 0) + 1)
        return engine.decisionFor(triggerId)
      },
      onDecision(triggerId, listener) {
        activeSubscriptions++
        totalSubscriptions++
        const unsub = engine.onDecision!(triggerId, listener)
        let called = false
        return () => {
          if (called) return
          called = true
          activeSubscriptions--
          unsub()
        }
      },
    }
    boundEngine = wrapped
    origBind(wrapped)
  }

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
  t.after(() => hub.close())

  // 1. Live turn taking ~300ms: decisionFor must run at most once (upfront check only).
  hub.receive(guiInstruct('req-ev-1', 'hello router'))
  await hub.drain()

  assert.equal(
    decisionForCounts.get('gui:instruct:req-ev-1'),
    1,
    'expected exactly 1 upfront decisionFor call with zero 50ms polling',
  )
  assert.equal(totalSubscriptions, 1)
  assert.equal(activeSubscriptions, 0, 'subscription must be cleaned up on resolution')

  // 2. Pre-committed decision before waitForCandidate subscribes: resolves immediately via upfront check.
  hub.receive(guiInstruct('req-ev-pre', 'pre-decided'))
  const preRes = boundEngine.route([
    { triggerId: 'gui:instruct:req-ev-pre', decision: 'direct', note: 'already_done' },
  ])
  assert.deepEqual(preRes.applied, ['gui:instruct:req-ev-pre'])

  const preRoutes = await session.route([
    {
      triggerId: 'gui:instruct:req-ev-pre',
      threadId: 'gui:req-ev-pre',
      strength: 'explicit',
      actor: 'alice',
      text: 'pre-decided',
      meta: {},
    },
  ])
  assert.deepEqual(preRoutes, [
    { triggerId: 'gui:instruct:req-ev-pre', decision: 'direct', note: 'already_done' },
  ])
  assert.equal(decisionForCounts.get('gui:instruct:req-ev-pre'), 1)
  assert.equal(activeSubscriptions, 0, 'pre-committed path must still unsubscribe cleanly')
})

test('PiMainSession.waitForCandidate falls back to polling when engine.onDecision is omitted', async (t) => {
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
      const id = `chatcmpl-${callIdx}`
      res.writeHead(200, { 'content-type': 'text/event-stream' })
      if (lastMsg.role === 'user') {
        setTimeout(() => {
          sendSseDelta(res, id, {
            role: 'assistant',
            tool_calls: [
              {
                index: 0,
                id: `tc-route-${callIdx}`,
                type: 'function',
                function: {
                  name: 'route',
                  arguments: JSON.stringify({
                    decisions: [{ triggerId: 'trig-stub-1', decision: 'ignore', note: 'polled' }],
                  }),
                },
              },
            ],
          })
          sendSseDelta(res, id, {}, 'tool_calls')
          res.end('data: [DONE]\n\n')
        }, 160)
        return
      }
      sendSseDelta(res, id, { role: 'assistant', content: 'ok' })
      sendSseDelta(res, id, {}, 'stop')
      res.end('data: [DONE]\n\n')
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))

  const baseUrl = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/v1`
  const dir = mkdtempSync(join(tmpdir(), 'sa-pi-poll-fallback-'))
  const session = new PiMainSession({
    dir,
    models: createStubModels(baseUrl),
    model: { provider: 'stub', modelId: 'm1' },
    cwd: dir,
  })
  await session.open()
  t.after(() => session.close())

  const decisions = new Map<string, { decision: 'ignore'; note?: string }>()
  let decisionForCalls = 0
  const minimalEngine: SessionEngine = {
    route(items) {
      for (const item of items) {
        decisions.set(item.triggerId, {
          decision: 'ignore',
          ...(item.note ? { note: item.note } : {}),
        })
      }
      return { applied: items.map((i) => i.triggerId), deduped: [], rejected: [] }
    },
    evalContext: () => ({ error: 'unused' }),
    reportContext: () => ({ error: 'unused' }),
    deliver: () => ({ delivered: false }),
    reply: () => ({ id: 'r-1', deduped: false }),
    decisionFor(triggerId) {
      decisionForCalls++
      return decisions.get(triggerId)
    },
  }
  session.bind(minimalEngine)

  const routes = await session.route([
    {
      triggerId: 'trig-stub-1',
      threadId: 'thread-stub-1',
      strength: 'explicit',
      actor: 'alice',
      text: 'stub test',
      meta: {},
    },
  ])
  assert.deepEqual(routes, [{ triggerId: 'trig-stub-1', decision: 'ignore', note: 'polled' }])
  assert.ok(
    decisionForCalls > 1,
    `expected polling fallback to call decisionFor multiple times, got ${decisionForCalls}`,
  )
})

test('recordTriggerDecision does not notify on rolled-back tx and isolates listener errors', async (t) => {
  // 1. Rolled-back transaction must never notify listeners.
  const db = openStore(':memory:')
  t.after(() => db.close())
  const notified: { triggerId: string; decision: string; note?: string }[] = []
  assert.throws(
    () =>
      tx(db, () => {
        recordTriggerDecision(
          {
            db,
            notifyDecision: (triggerId, d) =>
              notified.push({ triggerId, decision: d.decision, note: d.note }),
          },
          {
            triggerId: 'trig-rollback',
            threadId: 'thread-rollback',
            strength: 'explicit',
            basis: 'addressed',
            decision: 'accept',
            note: 'should_not_emit',
            ticketId: null,
            policyVersion: 'v1',
            candidate: {},
            at: 1_750_000_000_000,
          },
        )
        throw new Error('simulated failure after recordTriggerDecision')
      }),
    /simulated failure/,
  )
  await new Promise<void>((r) => queueMicrotask(r))
  assert.equal(notified.length, 0, 'rolled-back decision must not notify listeners')
  assert.equal(getLatestDecisionForTrigger(db, 'trig-rollback'), undefined)

  // 1b. Out-of-transaction onTxCommit hooks isolate thrown errors too.
  assert.doesNotThrow(() => {
    onTxCommit(db, () => {
      throw new Error('out-of-tx hook boom')
    })
  })

  // 2. One throwing onDecision listener must not break other listeners or the committed mutation.
  let engine!: SessionEngine
  const session: MainSession = {
    bind(e) {
      engine = e
    },
    async route(candidates: Candidate[]): Promise<Route[]> {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'ignore' }))
    },
  }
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
  t.after(() => hub.close())

  hub.receive(guiInstruct('req-err-iso', 'test isolation'))
  const triggerId = 'gui:instruct:req-err-iso'
  const received: { decision: string; note?: string }[] = []
  const unsub1 = engine.onDecision!(triggerId, () => {
    throw new Error('listener boom')
  })
  const unsub2 = engine.onDecision!(triggerId, (d) => {
    received.push(d)
  })
  t.after(() => {
    unsub1()
    unsub2()
  })

  const res = engine.route([{ triggerId, decision: 'direct', note: 'isolated' }])
  assert.deepEqual(res.applied, [triggerId])
  await new Promise<void>((r) => queueMicrotask(r))
  assert.deepEqual(received, [{ decision: 'direct', note: 'isolated' }])
})

test('all plan decision writers fire onDecision post-commit', async (t) => {
  let engine!: SessionEngine
  const session: MainSession = {
    bind(e) {
      engine = e
    },
    async route(candidates: Candidate[]): Promise<Route[]> {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'ignore' }))
    },
  }
  const stubPlanSessions: PlanSessions = {
    bind(_e: PlanEngine) {},
    async send(_card: PlanCardEvent) {},
    async close() {},
  }
  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    planSessions: stubPlanSessions,
    executor: new Runner({
      agent: new ScriptedAgent(readyWithPr('https://github.com/acme/app/pull/1')),
      workRoot: tempDbPath() + '.work',
    }),
  })
  hub.users.add('alice', { admin: true })
  t.after(() => hub.close())

  const waitEvent = (triggerId: string) =>
    new Promise<{ decision: string; note?: string }>((resolve) => {
      const unsub = engine.onDecision!(triggerId, (d) => {
        unsub()
        resolve(d)
      })
    })

  const enqueueGui = (reqId: string, text: string) => {
    hub.receive(guiInstruct(reqId, text))
    return `gui:instruct:${reqId}`
  }

  // 1. createPlanSession
  const tCreate = enqueueGui('plan-create', '/plan build feature')
  const pCreate = waitEvent(tCreate)
  const created = engine.createPlanSession!({ triggerId: tCreate, title: 'Feature Plan' })
  assert.equal(created.ok, true)
  if (!created.ok) return
  assert.deepEqual(await pCreate, { decision: 'accept', note: 'plan_session_created' })

  // 2. forwardToPlan (message)
  const tFwdMsg = enqueueGui('plan-fwd-msg', 'add a step')
  const pFwdMsg = waitEvent(tFwdMsg)
  const fwdMsg = engine.forwardToPlan!({
    triggerId: tFwdMsg,
    planRef: created.planId,
    humanIntent: 'message',
  })
  assert.equal(fwdMsg.ok, true)
  assert.deepEqual(await pFwdMsg, { decision: 'direct', note: 'plan_forwarded' })

  // Add a step and mark plan ready for approval via hub.createPlan
  const stepPlan = hub.createPlan({
    title: 'Exec Plan',
    initiator: 'alice',
    status: 'pending_review',
    steps: [{ stepKey: 's1', title: 'Step 1' }],
  })
  assert.equal(stepPlan.ok, true)
  if (!stepPlan.ok) return

  // 3. executePlan (backlog mode so we can also test startPlanBacklog)
  const tExec = enqueueGui('plan-exec', 'execute plan in backlog')
  const pExec = waitEvent(tExec)
  const execRes = engine.executePlan!({
    triggerId: tExec,
    planRef: stepPlan.plan.id,
    mode: 'backlog',
  })
  assert.equal(execRes.ok, true)
  assert.deepEqual(await pExec, { decision: 'accept', note: 'plan_executed' })

  // 4. startPlanBacklog
  const tBacklog = enqueueGui('plan-backlog', 'start backlog')
  const pBacklog = waitEvent(tBacklog)
  const backlogRes = engine.startPlanBacklog!({
    triggerId: tBacklog,
    planRef: stepPlan.plan.id,
  })
  assert.equal(backlogRes.ok, true)
  assert.deepEqual(await pBacklog, { decision: 'accept', note: 'plan_backlog_started' })

  // 5. forwardToPlan (approve)
  const approvePlan = hub.createPlan({
    title: 'Approve Plan',
    initiator: 'alice',
    status: 'pending_review',
    steps: [{ stepKey: 's1', title: 'Step 1' }],
  })
  assert.equal(approvePlan.ok, true)
  if (!approvePlan.ok) return
  const tApprove = enqueueGui('plan-approve', 'approve plan')
  const pApprove = waitEvent(tApprove)
  const approveRes = engine.forwardToPlan!({
    triggerId: tApprove,
    planRef: approvePlan.plan.id,
    humanIntent: 'approve',
    mode: 'auto',
  })
  assert.equal(approveRes.ok, true)
  assert.deepEqual(await pApprove, { decision: 'direct', note: 'plan_approved_forwarded' })

  // 6. forwardToPlan (accept): finish the approved plan's ticket, then accept the plan
  await hub.drain()
  for (const ticket of hub.tickets()) {
    if (!ticket.ended) hub.closeTicket(ticket.id, { login: 'alice', admin: true })
  }
  const tAccept = enqueueGui('plan-accept', 'accept plan')
  const pAccept = waitEvent(tAccept)
  const acceptRes = engine.forwardToPlan!({
    triggerId: tAccept,
    planRef: approvePlan.plan.id,
    humanIntent: 'accept',
  })
  assert.equal(acceptRes.ok, true)
  assert.deepEqual(await pAccept, { decision: 'direct', note: 'plan_accepted_forwarded' })

  // 7. revisePlan (manual plan -> applyDecision; and planning-ticket plan -> direct recordTriggerDecision)
  const revisePlan = hub.createPlan({
    title: 'Revise Plan',
    initiator: 'alice',
    status: 'pending_review',
    steps: [{ stepKey: 's1', title: 'Step 1' }],
  })
  assert.equal(revisePlan.ok, true)
  if (!revisePlan.ok) return
  const tRevise1 = enqueueGui('plan-revise-1', 'revise plan first time')
  const pRevise1 = waitEvent(tRevise1)
  const rev1 = engine.revisePlan!({ triggerId: tRevise1, planRef: revisePlan.plan.id })
  assert.equal(rev1.ok, true)
  assert.deepEqual(await pRevise1, { decision: 'accept', note: 'plan_revised' })

  const tRevise2 = enqueueGui('plan-revise-2', 'revise plan second time')
  const pRevise2 = waitEvent(tRevise2)
  const rev2 = engine.revisePlan!({ triggerId: tRevise2, planRef: revisePlan.plan.id })
  assert.equal(rev2.ok, true)
  assert.deepEqual(await pRevise2, { decision: 'attach', note: 'plan_revised' })
})
