// Hub plan-channel reply threading tests:
// - POST /api/v1/plans/message with optional replyToId resolves replyTo preview via guiReplyMeta
//   and persists both replyToId and replyTo on the conversation entry + PlanContextPayload.trigger.message
// - POST /api/v1/instruct with to: plan:<id> and replyToId resolves and persists replyToId + replyTo
// - Omitting replyToId remains backward compatible
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import {
  ScriptedPlanSessions,
  type PlanContextPayload,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import type { RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent } from '../support/fakes.ts'

class ScriptedRoleSessions implements RoleSessions {
  engine!: RoleEngine
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(_card: RoleCard): Promise<void> {}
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
    id: 'role_orch0001',
    name: 'plan_orchestrator',
    prompt: 'Orchestrate plans cleanly.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-4' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
  {
    id: 'role_code0001',
    name: 'coder',
    prompt: 'Implement cleanly.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-4' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
]

async function startApiServer(hub: ReturnType<typeof openHub>) {
  const clientApiHandlers = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => clientApiHandlers.clientApi(req, res))
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  const port = (srv.address() as AddressInfo).port
  const api = async (
    op: string,
    token: string,
    body?: unknown,
    method: 'POST' | 'GET' = 'POST',
  ) => {
    const url =
      method === 'GET' && body && typeof body === 'object'
        ? `http://127.0.0.1:${port}/api/v1/${op}?${new URLSearchParams(
            Object.entries(body as Record<string, string>),
          ).toString()}`
        : `http://127.0.0.1:${port}/api/v1/${op}`
    const r = await fetch(url, {
      method,
      headers: {
        Authorization: `Bearer ${token}`,
        ...(method === 'POST' ? { 'Content-Type': 'application/json' } : {}),
      },
      ...(method === 'POST' ? { body: JSON.stringify(body ?? {}) } : {}),
    })
    return { status: r.status, data: (await r.json()) as any }
  }
  return { srv, api }
}

test('plans/message and instruct(plan:<id>) persist replyToId and replyTo metadata and forward to PlanSession', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-reply-'))
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
  }
  const seenContexts: PlanContextPayload[] = []
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    const ctx = engine.planContext(card.planId)
    if (!('error' in ctx)) seenContexts.push(ctx)
  })
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions: new ScriptedRoleSessions(),
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Reply Threading Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'step', role: 'coder' }],
    })
    const planId = created.data.plan.id as number

    // 1. Legacy/normal message without replyToId stays backward compatible.
    const first = await api('plans/message', token, {
      planId,
      text: 'Initial plan question with details',
      requestId: 'plan-reply-1',
    })
    assert.equal(first.status, 200)
    const firstMsgId = first.data.messageId as number
    assert.ok(firstMsgId > 0)

    // Wait deterministically for PlanSession turn to process.
    await hub.drain()

    // 2. Reply via plans/message with replyToId.
    const second = await api('plans/message', token, {
      planId,
      text: 'Follow-up replying to the first message',
      requestId: 'plan-reply-2',
      replyToId: firstMsgId,
    })
    assert.equal(second.status, 200)

    await hub.drain()

    // 3. Reply via instruct with to: plan:<id> and replyToId.
    const third = await api('instruct', token, {
      to: `plan:${planId}`,
      text: 'Follow-up via instruct route',
      requestId: 'plan-reply-3',
      replyToId: firstMsgId,
    })
    assert.equal(third.status, 200)
    assert.equal(third.data.routedTo, 'plan_session')

    await hub.drain()

    const conv = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const people = (
      conv.data.items as {
        id: number
        speaker: string
        text: string
        replyToId?: number
        replyTo?: { id: number; author: string; preview: string }
      }[]
    ).filter((i) => i.speaker === 'person')

    assert.equal(people.length, 3)

    // First message had no replyToId.
    assert.equal(people[0].replyToId, undefined)
    assert.equal(people[0].replyTo, undefined)

    // Second message (plans/message) persisted replyToId and resolved replyTo preview.
    assert.equal(people[1].replyToId, firstMsgId)
    assert.deepEqual(people[1].replyTo, {
      id: firstMsgId,
      author: 'alice',
      preview: 'Initial plan question with details',
    })

    // Third message (instruct plan:<id>) also persisted replyToId and resolved replyTo preview.
    assert.equal(people[2].replyToId, firstMsgId)
    assert.deepEqual(people[2].replyTo, {
      id: firstMsgId,
      author: 'alice',
      preview: 'Initial plan question with details',
    })

    // PlanSession received replyToId and replyTo on trigger.message.
    const replyTurn = seenContexts.find((ctx) => ctx.trigger?.message?.id === second.data.messageId)
    assert.ok(replyTurn, 'expected PlanSession to observe the replied message')
    assert.equal(replyTurn.trigger?.message?.replyToId, firstMsgId)
    assert.deepEqual(replyTurn.trigger?.message?.replyTo, {
      id: firstMsgId,
      author: 'alice',
      preview: 'Initial plan question with details',
    })
  } finally {
    await new Promise<void>((r) => srv.close(() => r()))
    await hub.close()
  }
})

test('plans/message, instruct(plan:<id>), and Hub.sendPlanMessage enforce tenant and plan scope isolation on replyToId', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-reply-iso-'))
  let t = 1_700_001_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'ignore' as const }))
    },
  }
  const seenContexts: PlanContextPayload[] = []
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    const ctx = engine.planContext(card.planId)
    if (!('error' in ctx)) seenContexts.push(ctx)
  })
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: routerSession,
    roleSessions: new ScriptedRoleSessions(),
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const aliceToken = hub.users.add('alice', { admin: false })
  const bobToken = hub.users.add('bob', { admin: false })
  const { srv, api } = await startApiServer(hub)

  try {
    // Non-admin user A (alice) creates Plan 1 and Plan 3; non-admin user B (bob) creates Plan 2.
    const alicePlan1Res = await api('plans/create', aliceToken, {
      title: 'Alice Plan 1',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'step', role: 'coder' }],
    })
    const alicePlan1Id = alicePlan1Res.data.plan.id as number

    const alicePlan2Res = await api('plans/create', aliceToken, {
      title: 'Alice Plan 2',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'step', role: 'coder' }],
    })
    const alicePlan2Id = alicePlan2Res.data.plan.id as number

    const bobPlanRes = await api('plans/create', bobToken, {
      title: 'Bob Private Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'step', role: 'coder' }],
    })
    const bobPlanId = bobPlanRes.data.plan.id as number

    // Seed messages in Alice Plan 1, Alice Plan 2, Bob's Plan, and Alice's Main Session.
    const aliceP1Msg = await api('plans/message', aliceToken, {
      planId: alicePlan1Id,
      text: 'Alice message in plan 1',
      requestId: 'iso-a1',
    })
    assert.equal(aliceP1Msg.status, 200)
    const aliceP1MsgId = aliceP1Msg.data.messageId as number

    const aliceP2Msg = await api('plans/message', aliceToken, {
      planId: alicePlan2Id,
      text: 'Alice message in plan 2',
      requestId: 'iso-a2',
    })
    assert.equal(aliceP2Msg.status, 200)
    const aliceP2MsgId = aliceP2Msg.data.messageId as number

    const bobSecretMsg = await api('plans/message', bobToken, {
      planId: bobPlanId,
      text: 'TOP SECRET BOB PAYLOAD 98765',
      requestId: 'iso-b1',
    })
    assert.equal(bobSecretMsg.status, 200)
    const bobSecretMsgId = bobSecretMsg.data.messageId as number

    const aliceMainRes = await api('instruct', aliceToken, {
      text: 'Alice main session message',
      requestId: 'iso-main-1',
    })
    assert.equal(aliceMainRes.status, 200)
    await hub.drain()

    const aliceMainConv = await api('conversation', aliceToken, { to: 'main' }, 'GET')
    const aliceMainMsg = (aliceMainConv.data.items as { id: number; text: string }[]).find(
      (i) => i.text === 'Alice main session message',
    )
    assert.ok(aliceMainMsg, 'expected Alice main-session message to exist')

    const contextsBefore = seenContexts.length

    // 1. Cross-user isolation via plans/message: Alice cannot reference Bob's message ID.
    const crossUserPlanMsg = await api('plans/message', aliceToken, {
      planId: alicePlan1Id,
      text: 'Attempting to exfiltrate Bob message',
      requestId: 'iso-xuser-1',
      replyToId: bobSecretMsgId,
    })
    assert.equal(crossUserPlanMsg.status, 400)

    // 2. Cross-user isolation via instruct(plan:<id>): Alice cannot reference Bob's message ID.
    const crossUserInstruct = await api('instruct', aliceToken, {
      to: `plan:${alicePlan1Id}`,
      text: 'Attempting to exfiltrate Bob message via instruct',
      requestId: 'iso-xuser-2',
      replyToId: bobSecretMsgId,
    })
    assert.equal(crossUserInstruct.status, 400)

    // 3. Cross-plan isolation: Alice cannot reference her own message from Plan 2 inside Plan 1.
    const crossPlanMsg = await api('plans/message', aliceToken, {
      planId: alicePlan1Id,
      text: 'Attempting cross-plan reply',
      requestId: 'iso-xplan-1',
      replyToId: aliceP2MsgId,
    })
    assert.equal(crossPlanMsg.status, 400)

    // 4. Main-session isolation: Alice cannot reference a main-session message inside Plan 1.
    const mainSessionReply = await api('plans/message', aliceToken, {
      planId: alicePlan1Id,
      text: 'Attempting main-session reply inside plan',
      requestId: 'iso-main-reply',
      replyToId: aliceMainMsg.id,
    })
    assert.equal(mainSessionReply.status, 400)

    // 5. Nonexistent and non-number/non-string replyToId rejected uniformly.
    const missingReply = await api('plans/message', aliceToken, {
      planId: alicePlan1Id,
      text: 'Attempting nonexistent reply',
      requestId: 'iso-missing',
      replyToId: 999_999,
    })
    assert.equal(missingReply.status, 400)

    const boolReply = await api('plans/message', aliceToken, {
      planId: alicePlan1Id,
      text: 'Attempting boolean replyToId',
      requestId: 'iso-bool',
      replyToId: true,
    })
    assert.equal(boolReply.status, 400)

    const arrayReply = await api('instruct', aliceToken, {
      to: `plan:${alicePlan1Id}`,
      text: 'Attempting array replyToId',
      requestId: 'iso-array',
      replyToId: [aliceP1MsgId],
    })
    assert.equal(arrayReply.status, 400)

    // 6. Direct Hub.sendPlanMessage rejects cross-user replyToId in-transaction.
    const directHubRes = hub.sendPlanMessage(alicePlan1Id, {
      text: 'Direct hub cross-user attempt',
      by: { login: 'alice', admin: false },
      replyToId: bobSecretMsgId,
    })
    assert.equal(directHubRes.ok, false)
    if (!directHubRes.ok) assert.equal(directHubRes.status, 400)

    await hub.drain()

    // Confirm nothing was leaked into Alice's Plan 1 conversation or PlanSession context.
    assert.equal(seenContexts.length, contextsBefore)
    const aliceP1Conv = await api('conversation', aliceToken, { to: `plan:${alicePlan1Id}` }, 'GET')
    const serialized = JSON.stringify(aliceP1Conv.data)
    assert.ok(!serialized.includes('TOP SECRET BOB PAYLOAD'), 'must not leak Bob message text')
    const aliceP1People = (aliceP1Conv.data.items as { speaker: string }[]).filter(
      (i) => i.speaker === 'person',
    )
    assert.equal(aliceP1People.length, 1)

    // 7. Sanity check: non-admin Alice CAN reply to her own message in Plan 1.
    const validReply = await api('plans/message', aliceToken, {
      planId: alicePlan1Id,
      text: 'Valid self-plan reply',
      requestId: 'iso-valid-1',
      replyToId: aliceP1MsgId,
    })
    assert.equal(validReply.status, 200)
    await hub.drain()

    const aliceP1ConvAfter = await api(
      'conversation',
      aliceToken,
      { to: `plan:${alicePlan1Id}` },
      'GET',
    )
    const repliedEntry = (
      aliceP1ConvAfter.data.items as {
        id: number
        replyToId?: number
        replyTo?: { id: number; author: string; preview: string }
      }[]
    ).find((i) => i.id === validReply.data.messageId)
    assert.equal(repliedEntry?.replyToId, aliceP1MsgId)
    assert.deepEqual(repliedEntry?.replyTo, {
      id: aliceP1MsgId,
      author: 'alice',
      preview: 'Alice message in plan 1',
    })
  } finally {
    await new Promise<void>((r) => srv.close(() => r()))
    await hub.close()
  }
})
