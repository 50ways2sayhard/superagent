// Regression tests for conversation ownership checks on replyToId resolution:
// - Non-admin users cannot disclose another user's or admin's conversation message via
//   POST /api/v1/instruct, POST /api/v1/reply, or POST /api/v1/reopen.
// - Non-admin users still get full reply-quote behavior for their own conversation items,
//   and admins retain full access to reply to any conversation item.
// - Router eval enforces actor ownership on replyToId (and strips unowned replyTo metadata)
//   so persisted/direct triggers cannot inject cross-user plan mentions or previews.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import type { EvalContext, SessionEngine } from '../../src/hub/session/types.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import { ScriptedPlanSessions } from '../../src/hub/orchestration/plans/plan-sessions.ts'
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

test('non-admin replyToId cannot disclose cross-user messages via instruct, reply, or reopen', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-reply-iso-'))
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent },
    profiles: PROFILES,
    workRoot,
  })
  const observedEvals: EvalContext[] = []
  let routerEngine!: SessionEngine
  const mainSession: MainSession = {
    bind(engine) {
      routerEngine = engine
    },
    async route(candidates) {
      return candidates.map((c) => {
        const ctx = routerEngine.evalContext(c.triggerId)
        if (!('error' in ctx)) observedEvals.push(ctx)
        if (c.text === 'create alice ticket') {
          return {
            triggerId: c.triggerId,
            decision: 'accept' as const,
            role: 'coder',
          }
        }
        return { triggerId: c.triggerId, decision: 'ignore' as const }
      })
    },
  }
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin', 'alice', 'bob'],
    sources: [],
    mainSession,
    roleSessions: new ScriptedRoleSessions(),
    planSessions: new ScriptedPlanSessions(() => {}),
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const adminToken = hub.users.add('admin', { admin: true })
  const aliceToken = hub.users.add('alice', { admin: false })
  const bobToken = hub.users.add('bob', { admin: false })
  const { srv, api } = await startApiServer(hub)

  try {
    // Admin and Bob post inert private messages in main conversation.
    const adminPost = await api('instruct', adminToken, {
      text: 'ADMIN_SECRET_MARKER_XYZ123 private operational note',
      requestId: 'admin-secret-1',
    })
    assert.equal(adminPost.status, 200)
    const bobPost = await api('instruct', bobToken, {
      text: 'BOB_SECRET_MARKER_ABC999 private bob note',
      requestId: 'bob-secret-1',
    })
    assert.equal(bobPost.status, 200)
    await hub.drain()

    const adminConv = await api('conversation', adminToken, { to: 'main' }, 'GET')
    const adminItems = adminConv.data.items as Array<{ id: number; author: string; text: string }>
    const adminMsg = adminItems.find((i) => i.text.includes('ADMIN_SECRET_MARKER_XYZ123'))
    const bobMsg = adminItems.find((i) => i.text.includes('BOB_SECRET_MARKER_ABC999'))
    assert.ok(adminMsg, 'admin message must exist')
    assert.ok(bobMsg, 'bob message must exist')

    // Alice cannot see admin's or bob's message in GET /api/v1/conversation.
    const aliceConvBefore = await api('conversation', aliceToken, { to: 'main' }, 'GET')
    const aliceBeforeItems = aliceConvBefore.data.items as Array<{ id: number; text: string }>
    assert.ok(!aliceBeforeItems.some((i) => i.id === adminMsg.id || i.id === bobMsg.id))

    // Alice creates her own ticket.
    const aliceCreate = await api('instruct', aliceToken, {
      text: 'create alice ticket',
      requestId: 'alice-ticket-1',
    })
    assert.equal(aliceCreate.status, 200)
    await hub.drain()

    const aliceConvAfterCreate = await api('conversation', aliceToken, { to: 'main' }, 'GET')
    const aliceOwnMsg = (
      aliceConvAfterCreate.data.items as Array<{
        id: number
        author: string
        text: string
        ticketId?: string
      }>
    ).find((i) => i.author === 'alice' && i.text === 'create alice ticket')
    assert.ok(aliceOwnMsg?.ticketId, 'alice ticket should be created')
    const aliceTicketId = aliceOwnMsg.ticketId!

    // 1. POST /api/v1/reply with unowned adminMsg.id must NOT attach preview or echo replyToId.
    const probeReply = await api('reply', aliceToken, {
      ticketId: aliceTicketId,
      text: 'probe-reply-endpoint',
      requestId: 'alice-probe-reply-1',
      replyToId: adminMsg.id,
    })
    assert.equal(probeReply.status, 200)
    await hub.drain()

    const msgsAfterReply = await api('messages', aliceToken, { ticketId: aliceTicketId }, 'GET')
    assert.equal(msgsAfterReply.status, 200)
    const replyInputs = msgsAfterReply.data.inputs as Array<{ text: string }>
    assert.ok(
      !replyInputs.some(
        (inp) =>
          inp.text.includes('ADMIN_SECRET_MARKER_XYZ123') ||
          inp.text.includes(`[Replying to #${adminMsg.id}`),
      ),
      `unowned replyToId must not leak into ticket inputs: ${JSON.stringify(replyInputs)}`,
    )

    // 2. POST /api/v1/instruct with unowned bobMsg.id must NOT attach preview or echo replyToId.
    const probeInstruct = await api('instruct', aliceToken, {
      text: 'probe-instruct-endpoint',
      requestId: 'alice-probe-instruct-1',
      replyToId: bobMsg.id,
    })
    assert.equal(probeInstruct.status, 200)
    await hub.drain()

    const instructEval = observedEvals.find((e) => e.text === 'probe-instruct-endpoint')
    assert.ok(instructEval, 'expected router eval for probe-instruct-endpoint')
    assert.equal(instructEval.replyTo, undefined)

    // 3. POST /api/v1/reopen with unowned adminMsg.id must NOT attach preview or echo replyToId.
    const closeRes = await api('close', aliceToken, { ticketId: aliceTicketId })
    assert.equal(closeRes.status, 200)
    const probeReopen = await api('reopen', aliceToken, {
      ticketId: aliceTicketId,
      text: 'probe-reopen-endpoint',
      requestId: 'alice-probe-reopen-1',
      replyToId: adminMsg.id,
    })
    assert.equal(probeReopen.status, 200)
    await hub.drain()

    const msgsAfterReopen = await api('messages', aliceToken, { ticketId: aliceTicketId }, 'GET')
    assert.equal(msgsAfterReopen.status, 200)
    const reopenInputs = msgsAfterReopen.data.inputs as Array<{ text: string }>
    assert.ok(
      !reopenInputs.some(
        (inp) =>
          inp.text.includes('ADMIN_SECRET_MARKER_XYZ123') ||
          inp.text.includes(`[Replying to #${adminMsg.id}`),
      ),
      `unowned replyToId on reopen must not leak into ticket inputs: ${JSON.stringify(reopenInputs)}`,
    )

    // Verify none of alice's probe conversation entries stored unowned replyToId or replyTo.
    const aliceConvAfterProbes = await api('conversation', aliceToken, { to: 'main' }, 'GET')
    const aliceProbeItems = (
      aliceConvAfterProbes.data.items as Array<{
        text: string
        replyToId?: number
        replyTo?: { id?: number; preview?: string }
      }>
    ).filter((i) =>
      ['probe-reply-endpoint', 'probe-instruct-endpoint', 'probe-reopen-endpoint'].includes(i.text),
    )
    assert.equal(aliceProbeItems.length, 3)
    for (const item of aliceProbeItems) {
      assert.equal(item.replyToId, undefined, `${item.text} must not echo unowned replyToId`)
      assert.equal(item.replyTo, undefined, `${item.text} must not attach unowned replyTo`)
    }

    // 4. Non-admin alice CAN still reply to her own conversation item with quote preview.
    const ownReply = await api('reply', aliceToken, {
      ticketId: aliceTicketId,
      text: 'replying-to-own-message',
      requestId: 'alice-own-reply-1',
      replyToId: aliceOwnMsg.id,
    })
    assert.equal(ownReply.status, 200)
    await hub.drain()

    const msgsAfterOwn = await api('messages', aliceToken, { ticketId: aliceTicketId }, 'GET')
    const ownInputs = msgsAfterOwn.data.inputs as Array<{ text: string }>
    assert.ok(
      ownInputs.some((inp) =>
        inp.text.includes(`[Replying to #${aliceOwnMsg.id} (alice): create alice ticket]`),
      ),
      `own replyToId should preserve quote context: ${JSON.stringify(ownInputs)}`,
    )

    // 5. Admin CAN still reply to any user's conversation item.
    const adminReply = await api('instruct', adminToken, {
      text: 'admin-quoting-alice',
      requestId: 'admin-quote-alice-1',
      replyToId: aliceOwnMsg.id,
    })
    assert.equal(adminReply.status, 200)
    await hub.drain()

    const adminQuoteEval = observedEvals.find((e) => e.text === 'admin-quoting-alice')
    assert.ok(adminQuoteEval, 'expected router eval for admin-quoting-alice')
    assert.equal(adminQuoteEval.replyTo?.id, aliceOwnMsg.id)
    assert.equal(adminQuoteEval.replyTo?.preview, 'create alice ticket')
  } finally {
    srv.close()
    await hub.close()
    rmSync(workRoot, { recursive: true, force: true })
  }
})

test('router eval scopes replyToId lookup to actor ownership for non-admin triggers', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-eval-reply-iso-'))
  let t = 1_700_001_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent },
    profiles: PROFILES,
    workRoot,
  })
  const observedEvals: EvalContext[] = []
  let routerEngine!: SessionEngine
  const mainSession: MainSession = {
    bind(engine) {
      routerEngine = engine
    },
    async route(candidates) {
      return candidates.map((c) => {
        const ctx = routerEngine.evalContext(c.triggerId)
        if (!('error' in ctx)) observedEvals.push(ctx)
        return { triggerId: c.triggerId, decision: 'ignore' as const }
      })
    },
  }
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['admin', 'alice'],
    sources: [],
    mainSession,
    roleSessions: new ScriptedRoleSessions(),
    planSessions: new ScriptedPlanSessions(() => {}),
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const adminToken = hub.users.add('admin', { admin: true })
  hub.users.add('alice', { admin: false })
  const { srv, api } = await startApiServer(hub)

  try {
    // Admin creates a private plan and posts a message referencing it.
    const planRes = await api('plans/create', adminToken, {
      title: 'Admin Secret Plan',
      slug: 'admin-secret-plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'step 1', role: 'coder' }],
    })
    assert.equal(planRes.status, 200)
    const adminPlanId = planRes.data.plan.id as number

    const adminPlanMsgRes = await api('instruct', adminToken, {
      text: 'Discussing @plan:admin-secret-plan privately',
      requestId: 'admin-plan-mention-1',
    })
    assert.equal(adminPlanMsgRes.status, 200)
    await hub.drain()

    const adminConv = await api('conversation', adminToken, { to: 'main' }, 'GET')
    const adminPlanMsg = (adminConv.data.items as Array<{ id: number; text: string }>).find((i) =>
      i.text.includes('@plan:admin-secret-plan'),
    )
    assert.ok(adminPlanMsg, 'admin plan mention message must exist')

    // Simulate a legacy/persisted non-admin trigger carrying an unowned replyToId + replyTo.
    const aliceForgedEvent: GuiEvent = {
      source: 'gui',
      kind: 'instruct',
      requestId: 'legacy-alice-forged-1',
      login: 'alice',
      text: 'non-admin legacy trigger',
      replyToId: adminPlanMsg.id,
      replyTo: {
        id: adminPlanMsg.id,
        author: 'admin',
        preview: 'Discussing @plan:admin-secret-plan privately',
      },
    }
    hub.apiDeps.receive(aliceForgedEvent)
    hub.apiDeps.kick()
    await hub.drain()

    const aliceEval = observedEvals.find((e) => e.text === 'non-admin legacy trigger')
    assert.ok(aliceEval, 'expected router eval for non-admin legacy trigger')
    assert.equal(aliceEval.replyTo, undefined, 'unowned replyTo must be stripped for non-admin')
    assert.ok(
      !(aliceEval.mentionedPlans ?? []).some((p) => p.id === adminPlanId),
      `unowned replyToId must not inject admin plan into mentionedPlans: ${JSON.stringify(aliceEval.mentionedPlans)}`,
    )

    // Admin trigger referencing the same message retains plan mention and replyTo context.
    const adminValidEvent: GuiEvent = {
      source: 'gui',
      kind: 'instruct',
      requestId: 'admin-valid-reply-1',
      login: 'admin',
      text: 'admin valid reply trigger',
      replyToId: adminPlanMsg.id,
      replyTo: {
        id: adminPlanMsg.id,
        author: 'admin',
        preview: 'Discussing @plan:admin-secret-plan privately',
      },
    }
    hub.apiDeps.receive(adminValidEvent)
    hub.apiDeps.kick()
    await hub.drain()

    const adminEval = observedEvals.find((e) => e.text === 'admin valid reply trigger')
    assert.ok(adminEval, 'expected router eval for admin valid reply trigger')
    assert.equal(adminEval.replyTo?.id, adminPlanMsg.id)
    assert.ok(
      (adminEval.mentionedPlans ?? []).some((p) => p.id === adminPlanId),
      'admin replyToId should still resolve mentionedPlans',
    )
  } finally {
    srv.close()
    await hub.close()
    rmSync(workRoot, { recursive: true, force: true })
  }
})
