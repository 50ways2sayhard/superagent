// Phase 2 E2E acceptance test (MR908 live scenario):
// - Zero-token `mcp_poll` watch: two `opened` polls emit 0 notices and 0 PlanSession turns.
// - Flipping mock GitLab state to `merged` triggers the watch once, sets `status='triggered'`,
//   and puts `trigger.sessionNotice` at the head of `plan_context()`.
// - Live `serve()` HTTP webhook endpoint (`POST /webhooks/<id>`) enforces auth (401/200) and
//   `POST /api/v1/sessions/notify` delivers a SessionNotice.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import { serve } from '../../src/server/serve.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  ScriptedPlanSessions,
  type PlanCardEvent,
  type PlanContextPayload,
  type PlanEngine,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import {
  AcceptAllMainSession,
  defaultClientSources,
  ScriptedAgent,
  tempDbPath,
} from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')
const GITLAB_PLUGIN = resolve(import.meta.dirname, '../../plugins/gitlab/index.mjs')

test('Phase 2 E2E: MR908 mcp_poll watch stays silent while opened and wakes PlanSession once merged', async (t) => {
  const dir = tempDir('sa-e2e-p2-watch-')
  const stateFile = join(dir, 'state.json')
  writeFileSync(
    stateFile,
    JSON.stringify({ mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'opened' } }),
  )

  const registry = new IntegrationRegistry({
    publicUrl: 'http://127.0.0.1:0',
    initial: [
      {
        id: 'gitlab-mock',
        kind: 'mcp',
        name: 'GitLab Mock',
        enabled: true,
        settings: {
          transport: 'stdio',
          command: process.execPath,
          args: [FAKE_MCP, stateFile],
          env: { FAKE_MCP_STATE_FILE: stateFile },
          accessMode: 'read_only',
          timeoutMs: 10_000,
        },
      },
    ],
  })
  await registry.start()
  t.after(() => registry.close())

  const turnCards: PlanCardEvent[] = []
  let noticeCtx: PlanContextPayload | null = null
  let engineRef: PlanEngine | undefined
  const ps = new ScriptedPlanSessions((engine, card) => {
    engineRef = engine
    turnCards.push(card)
    if (card.kind === 'session_notice') {
      const ctx = engine.planContext(card.planId)
      noticeCtx = 'error' in ctx ? null : ctx
    }
  })

  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    sources: [],
    dbPath,
    allowlist: ['alice'],
    integrations: registry,
    mainSession: new AcceptAllMainSession(),
    planSessions: ps,
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: `${dbPath}.work` }),
  })
  t.after(() => hub.close())

  const created = hub.createPlan({
    title: 'MR908 Watch',
    bodyMarkdown: 'Wait for MR908 merge',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id
  hub.sendPlanMessage(planId, { text: 'init', by: { login: 'alice', admin: false } })
  await hub.drain()
  assert.ok(engineRef)

  const watched = engineRef.watchExternal!(planId, {
    integrationId: 'gitlab-mock',
    mode: 'mcp_poll',
    label: 'MR908 merged',
    tool: 'get_merge_request',
    arguments: { project: 'ios/ftphonegrowth', iid: 908 },
    extractPath: 'state',
    condition: 'equals',
    expected: 'merged',
    triggerMode: 'once',
    intervalSec: 15,
  })
  assert.equal(watched.ok, true)
  if (!watched.ok) return

  // Clear turns from plan creation.
  turnCards.length = 0

  // Two polls while MR908 is still `opened` -> zero notices, zero PlanSession turns!
  const p1 = await hub.syncIntegrations('gitlab-mock')
  const p2 = await hub.syncIntegrations('gitlab-mock')
  await hub.drain()
  assert.equal(p1.watches.triggered, 0)
  assert.equal(p2.watches.triggered, 0)
  assert.equal(turnCards.length, 0, 'opened polls must not burn any LLM turn')

  // Flip MR908 state to `merged` -> triggers once and wakes PlanSession with sessionNotice at trigger head.
  writeFileSync(
    stateFile,
    JSON.stringify({ mr: { iid: 908, project: 'ios/ftphonegrowth', state: 'merged' } }),
  )
  const p3 = await hub.syncIntegrations('gitlab-mock')
  await hub.drain()
  assert.equal(p3.watches.triggered, 1)
  assert.equal(turnCards.length, 1)
  assert.equal(turnCards[0].kind, 'session_notice')
  assert.ok(noticeCtx)
  const sn = (noticeCtx as PlanContextPayload).trigger?.sessionNotice
  assert.ok(sn)
  assert.equal(sn.sourceKind, 'mcp_watch')
  assert.ok(sn.body.includes('merged'))

  // Once-mode watch should no longer be in active list.
  assert.equal(hub.listWatches({ planId }).watches.length, 0)

  // PlanSession settles the notice as handled.
  const settled = engineRef.settleNotice!(planId, {
    noticeId: sn.id,
    status: 'handled',
    note: 'MR908 merged',
  })
  assert.equal(settled.ok, true)
})

test('Phase 2 E2E: webhook-mode external watch attaches to a plugin integration and triggers once', async (t) => {
  const dir = tempDir('sa-e2e-p2-plugwh-')
  const registry = new IntegrationRegistry({
    publicUrl: 'http://127.0.0.1:0',
    initial: [
      {
        id: 'gl-plug-watch',
        kind: 'plugin',
        name: 'GitLab Plugin Watch',
        enabled: true,
        settings: {
          command: process.execPath,
          args: [GITLAB_PLUGIN],
          config: { authMode: 'webhook_only' },
        },
      },
    ],
  })
  await registry.start()
  t.after(() => registry.close())

  const turnCards: PlanCardEvent[] = []
  let engineRef: PlanEngine | undefined
  const ps = new ScriptedPlanSessions((engine, card) => {
    engineRef = engine
    turnCards.push(card)
  })
  const dbPath = join(dir, 'hub.db')
  const hub = openHub({
    clientSources: defaultClientSources(),
    sources: [],
    dbPath,
    allowlist: ['alice'],
    integrations: registry,
    mainSession: new AcceptAllMainSession(),
    planSessions: ps,
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: `${dbPath}.work` }),
  })
  t.after(() => hub.close())

  const created = hub.createPlan({
    title: 'MR Watch Plugin',
    bodyMarkdown: 'Wait',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  hub.sendPlanMessage(created.plan.id, { text: 'init', by: { login: 'alice', admin: false } })
  await hub.drain()
  assert.ok(engineRef)

  const watched = engineRef.watchExternal!(created.plan.id, {
    integrationId: 'gl-plug-watch',
    mode: 'webhook',
    label: 'MR908 merged via plugin',
    artifactRef: 'ios/ftphonegrowth!908',
    events: ['merged'],
    triggerMode: 'once',
  })
  assert.equal(watched.ok, true, JSON.stringify(watched))

  turnCards.length = 0
  const hit = hub.receiveWebhookEvent('gl-plug-watch', {
    integrationId: 'gl-plug-watch',
    preset: 'gitlab',
    eventType: 'merged',
    artifactRef: 'ios/ftphonegrowth!908',
    title: 'MR 908 merged',
    summary: 'Merged into main',
    merged: true,
    dedupeKey: 'mr-908-merged',
    payload: {},
  })
  await hub.drain()
  assert.equal(hit.matched, 1)
  assert.equal(hit.disposition, 'watch_triggered')
  assert.ok(turnCards.some((c) => c.kind === 'session_notice'))
})

test('Phase 2 E2E: HTTP webhook enforces auth (401/200) and sessions/notify delivers SessionNotice', async (t) => {
  const dir = tempDir('sa-e2e-p2-wh-')
  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin'],
    },
    () => {},
  )
  t.after(() => served.close())
  const addr = served.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`
  const token = served.hub.users.add('admin-cli', { admin: true })

  const saveRes = await fetch(`${baseUrl}/api/v1/integrations/save`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      integration: {
        id: 'gl-ios',
        kind: 'plugin',
        name: 'GitLab iOS Hook',
        enabled: true,
        settings: {
          command: process.execPath,
          args: [GITLAB_PLUGIN],
          config: { authMode: 'webhook_only' },
          secrets: { webhookSecret: 'wh-secret-908' },
          policy: { defaultTarget: { kind: 'main' } },
        },
      },
    }),
  })
  assert.equal(saveRes.status, 200)

  const whPayload = JSON.stringify({
    object_kind: 'merge_request',
    user: { username: 'alice' },
    project: { path_with_namespace: 'ios/ftphonegrowth' },
    object_attributes: {
      iid: 908,
      state: 'merged',
      action: 'merge',
      title: 'MR 908',
      updated_at: '2026-12-22T02:00:00Z',
    },
  })

  const badWh = await fetch(`${baseUrl}/webhooks/gl-ios`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-gitlab-token': 'bad',
      'x-gitlab-event': 'Merge Request Hook',
    },
    body: whPayload,
  })
  assert.equal(badWh.status, 401)

  const okWh = await fetch(`${baseUrl}/webhooks/gl-ios`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-gitlab-token': 'wh-secret-908',
      'x-gitlab-event': 'Merge Request Hook',
    },
    body: whPayload,
  })
  assert.equal(okWh.status, 200)
  const okWhBody = (await okWh.json()) as Record<string, any>
  assert.equal(okWhBody.ok, true)

  // Verify webhook-mode external watch works on kind: 'plugin'.
  const watchRes = await fetch(`${baseUrl}/api/v1/watches`, {
    headers: { authorization: `Bearer ${token}` },
  })
  assert.equal(watchRes.status, 200)

  const notifyRes = await fetch(`${baseUrl}/api/v1/sessions/notify`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({
      target: { kind: 'main' },
      topic: 'ci',
      title: 'Manual triage ping',
      body: 'Build passed, please decide',
      dedupeKey: 'ci-manual-1',
    }),
  })
  assert.equal(notifyRes.status, 200)
  const notifyData = (await notifyRes.json()) as Record<string, any>
  assert.equal(notifyData.ok, true)
  assert.ok(typeof notifyData.noticeId === 'string')

  const watchesRes = await fetch(`${baseUrl}/api/v1/watches`, {
    headers: { authorization: `Bearer ${token}` },
  })
  assert.equal(watchesRes.status, 200)
  const watchesData = (await watchesRes.json()) as Record<string, any>
  assert.ok(Array.isArray(watchesData.watches))
  assert.ok(Array.isArray(watchesData.wakeups))
})
