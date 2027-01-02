// Regression tests for GET /api/v1/governance/summary:
// - Returns accurate cronCount, pendingWakeupCount, activeWatchCount, hooksSupported, and pluginSources.
// - Preserves exact non-admin caller scoping for activeWatchCount and pendingWakeupCount.
// - Avoids N+1 cron lookups, hook_run queries, and installedPlugins() filesystem discovery.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { createClientApi, type ClientApiDeps } from '../../src/api/http.ts'
import type { RedactedIntegrationView } from '../../src/domain/integration.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { Users } from '../../src/hub/store/users.ts'
import { insertPlan } from '../../src/hub/repos/plans.ts'
import { insertTicket } from '../../src/hub/repos/tickets.ts'
import { insertExternalWatch, type ExternalWatchRecord } from '../../src/hub/repos/watches.ts'
import { insertScheduledWakeup, type ScheduledWakeupRecord } from '../../src/hub/repos/wakeups.ts'
import { clientHub } from '../support/client-hub.ts'

function makeWatch(
  overrides: Partial<ExternalWatchRecord> &
    Pick<ExternalWatchRecord, 'id' | 'ownerKind' | 'ownerId' | 'target'>,
): ExternalWatchRecord {
  return {
    integrationId: 'test-mcp',
    mode: 'mcp_poll',
    label: `watch ${overrides.id}`,
    spec: { tool: 'status', arguments: {}, condition: 'changed' },
    triggerMode: 'once',
    status: 'active',
    intervalSec: 60,
    nextPollAt: Date.now() + 60_000,
    createdBy: overrides.ownerId,
    createdAt: Date.now(),
    ...overrides,
  }
}

function makeWakeup(
  overrides: Partial<Omit<ScheduledWakeupRecord, 'firedAt'>> &
    Pick<ScheduledWakeupRecord, 'id' | 'ownerKind' | 'ownerId'>,
): Omit<ScheduledWakeupRecord, 'firedAt'> {
  return {
    wakeKey: `key_${overrides.id}`,
    about: `wakeup ${overrides.id}`,
    wakeAt: Date.now() + 60_000,
    status: 'pending',
    autoChainCount: 1,
    createdAt: Date.now(),
    ...overrides,
  }
}

test('GET /api/v1/governance/summary returns accurate counts and caller-scoped watches/wakeups', async (t) => {
  const h = await clientHub(t)
  const adminToken = h.tokens.alice
  const bobToken = h.tokens.bob
  const carolToken = h.hub.users.add('carol')
  const readonlyDebugToken = h.hub.users.add('debugger', { scope: 'readonly_debug' })

  // Add 2 cron jobs
  h.hub.saveCronJob('alice', {
    job: 'nightly-audit',
    cron: '0 2 * * *',
    prompt: 'Run nightly audit',
    enabled: true,
  })
  h.hub.saveCronJob('alice', {
    job: 'weekly-digest',
    cron: '0 9 * * 1',
    prompt: 'Send weekly digest',
    enabled: false,
  })

  const db = openStore(h.dbPath)
  t.after(() => db.close())

  const now = Date.now()
  const carolPlanId = insertPlan(db, {
    sessionId: 'plan-sess-carol',
    slug: 'carol-plan',
    title: 'Carol Plan',
    summary: 'summary',
    bodyMarkdown: '# plan',
    status: 1,
    projectId: null,
    projectName: null,
    authorRole: null,
    orchestratorRoleId: null,
    orchestratorRole: null,
    planningTicketId: null,
    initiator: 'carol',
    syncToProjectFile: false,
    createdAt: now,
    updatedAt: now,
  })
  const bobPlanId = insertPlan(db, {
    sessionId: 'plan-sess-bob',
    slug: 'bob-plan',
    title: 'Bob Plan',
    summary: 'summary',
    bodyMarkdown: '# plan',
    status: 1,
    projectId: null,
    projectName: null,
    authorRole: null,
    orchestratorRoleId: null,
    orchestratorRole: null,
    planningTicketId: null,
    initiator: 'bob',
    syncToProjectFile: false,
    createdAt: now,
    updatedAt: now,
  })

  insertTicket(db, {
    id: 'T-carol-1',
    shortName: 'carol-t1',
    mandate: { goal: 'Carol ticket' },
    channel: { source: 'gui', channel: 'gui:carol', user: 'carol' },
    placement: {
      capability: 'general',
      dataClass: 'standard',
      source: 'gui',
      initiator: 'carol',
    },
    createdAt: now,
  })

  // Carol owns 2 active watches + 1 cancelled watch (should not be counted)
  insertExternalWatch(
    db,
    makeWatch({
      id: 'w_carol_plan',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      target: { kind: 'plan', planId: carolPlanId },
      status: 'active',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'w_carol_ticket',
      ownerKind: 'ticket',
      ownerId: 'T-carol-1',
      target: { kind: 'ticket', ticketId: 'T-carol-1' },
      status: 'active',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'w_carol_cancelled',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      target: { kind: 'plan', planId: carolPlanId },
      status: 'cancelled',
    }),
  )
  // Bob owns 1 active watch
  insertExternalWatch(
    db,
    makeWatch({
      id: 'w_bob_plan',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      target: { kind: 'plan', planId: bobPlanId },
      status: 'active',
    }),
  )

  // Carol owns 1 pending wakeup + 1 fired wakeup; Bob owns 2 pending wakeups
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wu_carol_1',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      status: 'pending',
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wu_carol_fired',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      status: 'fired',
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wu_bob_1',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      status: 'pending',
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wu_bob_2',
      ownerKind: 'plan',
      ownerId: String(bobPlanId),
      status: 'pending',
    }),
  )

  const getSummary = async (token: string) => {
    const res = await fetch(`${h.url}/api/v1/governance/summary`, {
      headers: { authorization: `Bearer ${token}` },
    })
    assert.equal(res.status, 200)
    return (await res.json()) as {
      cronCount: number
      pendingWakeupCount: number
      activeWatchCount: number
      hooksSupported: boolean
      pluginSources: unknown[]
    }
  }
  const getWatches = async (token: string) => {
    const res = await fetch(`${h.url}/api/v1/watches`, {
      headers: { authorization: `Bearer ${token}` },
    })
    assert.equal(res.status, 200)
    return (await res.json()) as { watches: unknown[]; wakeups: unknown[] }
  }

  // Admin sees all active watches (3) and all pending wakeups (3)
  const adminSummary = await getSummary(adminToken)
  assert.equal(adminSummary.cronCount, 2)
  assert.equal(adminSummary.activeWatchCount, 3)
  assert.equal(adminSummary.pendingWakeupCount, 3)
  assert.equal(adminSummary.hooksSupported, true)
  assert.deepEqual(adminSummary.pluginSources, [])

  // readonly_debug caller has global read visibility
  const debugSummary = await getSummary(readonlyDebugToken)
  assert.equal(debugSummary.cronCount, 2)
  assert.equal(debugSummary.activeWatchCount, 3)
  assert.equal(debugSummary.pendingWakeupCount, 3)

  // Non-admin Carol sees only Carol's watches (2) and wakeups (1), matching GET /api/v1/watches
  const carolSummary = await getSummary(carolToken)
  const carolWatches = await getWatches(carolToken)
  assert.equal(carolSummary.cronCount, 2)
  assert.equal(carolSummary.activeWatchCount, carolWatches.watches.length)
  assert.equal(carolSummary.activeWatchCount, 2)
  assert.equal(carolSummary.pendingWakeupCount, carolWatches.wakeups.length)
  assert.equal(carolSummary.pendingWakeupCount, 1)

  // Non-admin Bob sees only Bob's watches (1) and wakeups (2), matching GET /api/v1/watches
  const bobSummary = await getSummary(bobToken)
  const bobWatches = await getWatches(bobToken)
  assert.equal(bobSummary.cronCount, 2)
  assert.equal(bobSummary.activeWatchCount, bobWatches.watches.length)
  assert.equal(bobSummary.activeWatchCount, 1)
  assert.equal(bobSummary.pendingWakeupCount, bobWatches.wakeups.length)
  assert.equal(bobSummary.pendingWakeupCount, 2)
})

test('governance/summary avoids installedPlugins(), cronJobs(), and listHookRuns() and returns 501 when disabled', async (t) => {
  const db = openStore(':memory:')
  t.after(() => db.close())
  const users = new Users({ db, now: () => Date.now() })
  const token = users.add('alice', { admin: true })

  let installedPluginsCalls = 0
  let cronJobsCalls = 0
  let listHookRunsCalls = 0
  let listWatchesCalls = 0

  const pluginIntegrations: RedactedIntegrationView[] = [
    {
      id: 'lark-main',
      kind: 'plugin',
      name: 'Lark Default',
      enabled: true,
      settings: { display: { label: '飞书团队', accentColor: '#3370FF' } },
      secretStatus: {},
      status: {
        state: 'connected',
        pluginMeta: {
          name: 'lark-cli',
          sourceName: 'Lark',
          humanChannel: true,
          display: { label: 'Lark', avatar: '🐦', accentColor: '#00AAFF' },
        },
      },
    },
    {
      id: 'mcp-github',
      kind: 'mcp',
      name: 'GitHub MCP',
      enabled: true,
      settings: { transport: 'stdio' },
      secretStatus: {},
      status: { state: 'connected' },
    },
  ]

  const baseDeps: ClientApiDeps = {
    users,
    status: () => ({ paused: false, health: { ok: true, items: [] } }),
    listIntegrations: () => pluginIntegrations,
    installedPlugins: async () => {
      installedPluginsCalls++
      return []
    },
    cronJobs: () => {
      cronJobsCalls++
      return []
    },
    listHookRuns: () => {
      listHookRunsCalls++
      return []
    },
    listWatches: () => {
      listWatchesCalls++
      return { watches: [], wakeups: [] }
    },
    governanceSummary: () => ({
      cronCount: 4,
      pendingWakeupCount: 1,
      activeWatchCount: 2,
      hooksSupported: true,
      pluginSources: [
        {
          source: 'lark',
          label: '飞书团队',
          avatar: '🐦',
          accentColorHex: '#3370FF',
          humanChannel: true,
          integrationId: 'lark-main',
        },
      ],
    }),
  } as unknown as ClientApiDeps

  const { clientApi } = createClientApi(baseDeps)
  const server = createServer((req, res) => void clientApi(req, res))
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  t.after(() => server.close())
  const port = (server.address() as AddressInfo).port

  const res = await fetch(`http://127.0.0.1:${port}/api/v1/governance/summary`, {
    headers: { authorization: `Bearer ${token}` },
  })
  assert.equal(res.status, 200)
  const body = (await res.json()) as {
    cronCount: number
    pendingWakeupCount: number
    activeWatchCount: number
    hooksSupported: boolean
    pluginSources: Array<Record<string, unknown>>
  }
  assert.equal(body.cronCount, 4)
  assert.equal(body.pendingWakeupCount, 1)
  assert.equal(body.activeWatchCount, 2)
  assert.equal(body.hooksSupported, true)
  assert.deepEqual(body.pluginSources, [
    {
      source: 'lark',
      label: '飞书团队',
      avatar: '🐦',
      accentColorHex: '#3370FF',
      humanChannel: true,
      integrationId: 'lark-main',
    },
  ])
  assert.equal(installedPluginsCalls, 0)
  assert.equal(cronJobsCalls, 0)
  assert.equal(listHookRunsCalls, 0)
  assert.equal(listWatchesCalls, 0)

  // When governanceSummary is absent on deps, route returns 501
  const { governanceSummary: _omitted, ...legacyDeps } = baseDeps
  const { clientApi: legacyApi } = createClientApi(legacyDeps)
  const legacyServer = createServer((req, res) => void legacyApi(req, res))
  await new Promise<void>((resolve) => legacyServer.listen(0, '127.0.0.1', resolve))
  t.after(() => legacyServer.close())
  const legacyPort = (legacyServer.address() as AddressInfo).port

  const legacyRes = await fetch(`http://127.0.0.1:${legacyPort}/api/v1/governance/summary`, {
    headers: { authorization: `Bearer ${token}` },
  })
  assert.equal(legacyRes.status, 501)
})
