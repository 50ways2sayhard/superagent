import { test } from 'node:test'
import assert from 'node:assert/strict'
import type {
  IntegrationManagerPort,
  McpSessionBridge,
  RedactedIntegrationView,
} from '../../src/domain/integration.ts'
import type { Ctx, HubChangeEvent } from '../../src/hub/engine/context.ts'
import { openStore } from '../../src/hub/store/db.ts'
import {
  cancelSessionWakeup,
  createMcpSessionBridge,
  listSessionWatches,
  requestSessionMcpAccess,
  scheduleSessionWakeup,
  unwatchSessionExternal,
  watchSessionExternal,
  type SessionBridgeOwner,
} from '../../src/hub/orchestration/session-bridge.ts'
import {
  createMcpToolsRefresher,
  type AuthorizedMcpToolSet,
} from '../../src/adapters/sessions/shared/mcp-codemode.ts'

function makeMcpIntegration(
  overrides: Partial<RedactedIntegrationView> = {},
): RedactedIntegrationView {
  return {
    id: 'linear',
    name: 'Linear MCP',
    kind: 'mcp',
    enabled: true,
    settings: {
      transport: 'stdio',
      command: 'echo',
      accessMode: 'read_only',
    },
    status: {
      state: 'connected',
      discoveredTools: [{ name: 'get_issue', description: 'Get issue', inputSchema: {} }],
    },
    createdAt: 1000,
    updatedAt: 1000,
    ...overrides,
  } as RedactedIntegrationView
}

function makeTestCtx(opts?: {
  now?: number
  integrations?: Partial<IntegrationManagerPort>
  notifyChange?: (ev: HubChangeEvent) => void
  createAgentProposal?: NonNullable<Ctx['hooks']>['createAgentProposal']
}): Ctx {
  const db = openStore(':memory:')
  const now = opts?.now ?? 1_700_000_000_000
  return {
    db,
    now: () => now,
    sources: new Map(),
    executor: {} as Ctx['executor'],
    mainSession: {} as Ctx['mainSession'],
    allowlist: [],
    settings: {} as Ctx['settings'],
    roles: [],
    projects: [],
    timing: {} as Ctx['timing'],
    rules: [],
    policyVersion: 'test',
    notifyChange: opts?.notifyChange,
    integrations: opts?.integrations as IntegrationManagerPort | undefined,
    hooks: opts?.createAgentProposal
      ? { createAgentProposal: opts.createAgentProposal }
      : undefined,
  }
}

test('createMcpSessionBridge returns undefined without integrations and filters/delegates MCP servers', async () => {
  assert.equal(createMcpSessionBridge({ integrations: undefined }), undefined)

  const mcpView = makeMcpIntegration()
  const rwView = makeMcpIntegration({
    id: 'jira',
    name: 'Jira',
    enabled: true,
    settings: { transport: 'http', url: 'http://localhost', accessMode: 'read_write' },
    status: { state: 'connected', discoveredTools: [] },
  })
  const disabledView = makeMcpIntegration({ id: 'disabled-mcp', enabled: false })
  const pluginView = {
    ...makeMcpIntegration({ id: 'slack' }),
    kind: 'plugin',
  } as unknown as RedactedIntegrationView

  const views = new Map<string, RedactedIntegrationView>([
    [mcpView.id, mcpView],
    [rwView.id, rwView],
    [disabledView.id, disabledView],
    [pluginView.id, pluginView],
  ])

  const callCalls: unknown[] = []
  let unsubbed = false
  const bridge = createMcpSessionBridge({
    integrations: {
      list: () => [...views.values()],
      get: (id: string) => views.get(id) ?? null,
      listMcpTools: async (id: string) => {
        if (id === 'jira') throw new Error('unreachable')
        return [{ name: 'get_issue', description: 'Get issue', inputSchema: {} }]
      },
      callMcpTool: async (
        serverId: string,
        toolName: string,
        args: Record<string, unknown>,
        opts?: { readOnly?: boolean; timeoutMs?: number },
      ) => {
        callCalls.push({ serverId, toolName, args, opts })
        return {
          content: [{ type: 'text', text: 'done' }],
          isError: false,
          rawText: 'done',
          truncated: false,
        }
      },
      subscribeChanged: () => () => {
        unsubbed = true
      },
    } as unknown as IntegrationManagerPort,
  })
  assert.ok(bridge)

  const servers = bridge.servers(['linear'])
  assert.deepEqual(
    servers.map((s) => ({
      id: s.id,
      granted: s.granted,
      accessMode: s.accessMode,
      toolCount: s.toolCount,
    })),
    [
      { id: 'linear', granted: true, accessMode: 'read_only', toolCount: 1 },
      { id: 'jira', granted: false, accessMode: 'read_write', toolCount: 0 },
      { id: 'disabled-mcp', granted: false, accessMode: 'read_only', toolCount: 1 },
    ],
  )

  const tools = await bridge.toolsForServers(['linear', 'jira', 'disabled-mcp', 'slack', 'missing'])
  assert.equal(tools.length, 1)
  assert.equal(tools[0].serverId, 'linear')
  assert.equal(tools[0].accessMode, 'read_only')

  const callRes = await bridge.callTool('linear', 'get_issue', { id: 1 }, { readOnly: true })
  assert.equal(callRes.isError, false)
  assert.equal(callRes.rawText, 'done')
  assert.equal(callCalls.length, 1)

  const unsub = bridge.subscribeChanged?.(() => {})
  unsub?.()
  assert.equal(unsubbed, true)
})

test('requestSessionMcpAccess validates integration/gate, builds L2 proposal, and invokes onMutated only on success', () => {
  const existing = makeMcpIntegration({ id: 'github', name: 'GitHub', enabled: false })
  const missingCtx = makeTestCtx({
    integrations: { get: () => undefined } as unknown as IntegrationManagerPort,
  })
  assert.deepEqual(
    requestSessionMcpAccess(
      missingCtx,
      { integrationId: '  GitHub ', reason: 'need access' },
      {
        triggerId: (id, now) => `plan:1:mcp_req:${id}:${now}`,
        actor: 'alice',
        summary: (name) => `Plan #1 申请外部接入权限：${name}`,
      },
    ),
    {
      ok: false,
      error: 'integration "github" not found; ask user to configure it in Settings -> Integrations',
    },
  )

  const noGateCtx = makeTestCtx({
    integrations: {
      get: (id: string) => (id === 'github' ? existing : undefined),
    } as unknown as IntegrationManagerPort,
  })
  assert.deepEqual(
    requestSessionMcpAccess(
      noGateCtx,
      { integrationId: 'github', reason: 'need access' },
      {
        triggerId: (id, now) => `plan:1:mcp_req:${id}:${now}`,
        actor: 'alice',
        summary: (name) => `Plan #1 申请外部接入权限：${name}`,
      },
    ),
    { ok: false, error: 'proposal gate unavailable on this hub' },
  )

  const proposals: unknown[] = []
  let mutated = 0
  const ctx = makeTestCtx({
    now: 42_000,
    integrations: {
      get: (id: string) => (id === 'github' ? existing : undefined),
    } as unknown as IntegrationManagerPort,
    createAgentProposal: (_c, input) => {
      proposals.push(input)
      return { proposalId: 'prop_1', status: 'pending' }
    },
  })
  const res = requestSessionMcpAccess(
    ctx,
    {
      integrationId: 'GitHub',
      reason: '  need write access  ',
      enableServer: true,
      accessMode: 'read_write',
    },
    {
      triggerId: (id, now) => `plan:7:mcp_req:${id}:${now}`,
      actor: 'alice',
      summary: (name) => `Plan #7 申请外部接入权限：${name}`,
      grantToRole: 'orchestrator',
      payload: { planId: 7 },
      planId: 7,
      onMutated: () => {
        mutated += 1
      },
    },
  )
  assert.deepEqual(res, { ok: true, proposalId: 'prop_1', status: 'pending' })
  assert.equal(mutated, 1)
  assert.deepEqual(proposals[0], {
    triggerId: 'plan:7:mcp_req:github:42000',
    actor: 'alice',
    domain: 'integrations',
    action: 'grant_access',
    riskLevel: 'L2',
    summary: 'Plan #7 申请外部接入权限：GitHub',
    diff: {
      items: [
        { field: 'integration', after: 'GitHub (github)' },
        { field: 'enabled', before: 'false', after: 'true' },
        { field: 'accessMode', before: 'read_only', after: 'read_write' },
        { field: 'grantToRole', after: '@orchestrator' },
      ],
      warnings: ['need write access'],
    },
    payload: {
      integrationId: 'github',
      planId: 7,
      enableServer: true,
      accessMode: 'read_write',
      grantToRole: 'orchestrator',
    },
    planId: 7,
  })
})

test('watch/unwatch/list/scheduleWakeup/cancelWakeup preserve owner isolation, error messages, and side-effect ordering', () => {
  const events: string[] = []
  const notifications: HubChangeEvent[] = []
  const ctx = makeTestCtx({
    now: 1_700_000_000_000,
    integrations: {
      get: (id: string) => (id === 'linear' ? makeMcpIntegration({ id: 'linear' }) : undefined),
    } as unknown as IntegrationManagerPort,
    notifyChange: (ev) => {
      events.push(`notify:${ev.kind}`)
      notifications.push(ev)
    },
  })

  const planOwner: SessionBridgeOwner = {
    ownerKind: 'plan',
    ownerId: '12',
    target: { kind: 'plan', planId: 12 },
    createdBy: 'plan:12',
    notFoundTarget: 'plan #12',
    notifyChange: { kind: 'watches', planId: 12 },
  }
  const ticketOwner: SessionBridgeOwner = {
    ownerKind: 'ticket',
    ownerId: 't_99',
    target: { kind: 'ticket', ticketId: 't_99' },
    createdBy: 'role:dev:t_99',
    notFoundTarget: 'ticket t_99',
    notifyChange: { kind: 'watches', ticketId: 't_99' },
  }

  assert.deepEqual(
    watchSessionExternal(ctx, planOwner, {
      integrationId: 'linear',
      mode: 'mcp_poll',
      label: 'missing tool',
    }),
    { ok: false, error: 'mcp_poll watch requires `tool`' },
  )

  const watchRes = watchSessionExternal(
    ctx,
    planOwner,
    {
      integrationId: 'linear',
      mode: 'mcp_poll',
      label: 'watch issue',
      tool: 'get_issue',
    },
    { onMutated: () => events.push('watch:mutated') },
  )
  assert.equal(watchRes.ok, true)
  if (!watchRes.ok) return
  assert.ok(events.includes('watch:mutated'))

  // Ticket owner cannot cancel plan owner's watch and gets ticket-specific error string.
  assert.deepEqual(unwatchSessionExternal(ctx, ticketOwner, { watchId: watchRes.watchId }), {
    ok: false,
    error: `watch ${watchRes.watchId} not found on ticket t_99`,
  })

  assert.equal(listSessionWatches(ctx, planOwner).watches.length, 1)
  assert.equal(listSessionWatches(ctx, ticketOwner).watches.length, 0)

  events.length = 0
  notifications.length = 0
  const wakeRes = scheduleSessionWakeup(
    ctx,
    planOwner,
    { key: 'check-ci', about: 'Check CI status', afterSeconds: 120 },
    { onMutated: () => events.push('wakeup:mutated') },
  )
  assert.equal(wakeRes.ok, true)
  // Exact side-effect order: onMutated runs BEFORE notifyChange.
  assert.deepEqual(events, ['wakeup:mutated', 'notify:watches'])
  assert.deepEqual(notifications, [{ kind: 'watches', planId: 12 }])

  assert.equal(listSessionWatches(ctx, planOwner).wakeups.length, 1)

  notifications.length = 0
  const cancelRes = cancelSessionWakeup(ctx, planOwner, { key: '  check-ci  ' })
  assert.deepEqual(cancelRes, { ok: true, cancelled: true })
  assert.deepEqual(notifications, [{ kind: 'watches', planId: 12 }])

  notifications.length = 0
  const unwatchRes = unwatchSessionExternal(ctx, planOwner, { watchId: watchRes.watchId })
  assert.deepEqual(unwatchRes, { ok: true, cancelled: true })
  assert.deepEqual(notifications, [{ kind: 'watches', planId: 12 }])
})

test('toolsForServers deduplicates IDs, runs with bounded concurrency, preserves input order, and skips failures', async () => {
  const ids = ['s1', 's2', 's3', 's4', 's5', 's6']
  // Reverse delays so later servers finish sooner than earlier ones, verifying order preservation.
  const delays: Record<string, number> = {
    s1: 70,
    s2: 60,
    s3: 50,
    s4: 40,
    s5: 30,
    s6: 20,
  }
  const views = new Map<string, RedactedIntegrationView>(
    ids.map((id) => [
      id,
      makeMcpIntegration({
        id,
        name: `Server ${id}`,
        enabled: true,
        settings: {
          transport: 'http',
          url: `http://localhost/${id}`,
          accessMode: id === 's2' ? 'read_write' : 'read_only',
        },
      }),
    ]),
  )
  views.set('disabled', makeMcpIntegration({ id: 'disabled', enabled: false }))

  let inFlight = 0
  let maxInFlight = 0
  const callCounts = new Map<string, number>()

  const bridge = createMcpSessionBridge({
    integrations: {
      list: () => [...views.values()],
      get: (id: string) => views.get(id) ?? null,
      listMcpTools: async (id: string) => {
        callCounts.set(id, (callCounts.get(id) ?? 0) + 1)
        inFlight += 1
        maxInFlight = Math.max(maxInFlight, inFlight)
        try {
          await new Promise((r) => setTimeout(r, delays[id] ?? 10))
          if (id === 's4') throw new Error('boom')
          return [{ name: `${id}_tool`, description: id, inputSchema: {} }]
        } finally {
          inFlight -= 1
        }
      },
      callMcpTool: async () => {
        throw new Error('unused')
      },
      subscribeChanged: () => () => {},
    } as unknown as IntegrationManagerPort,
  })
  assert.ok(bridge)

  const startedAt = Date.now()
  // Include duplicates, a disabled server, and a missing server.
  const result = await bridge.toolsForServers([
    's1',
    's2',
    's1',
    'disabled',
    's3',
    's4',
    's5',
    's6',
    's2',
    'missing',
  ])
  const elapsedMs = Date.now() - startedAt

  // Sequential sum would be 270ms; bounded parallel (limit 4) should complete well under 200ms.
  assert.ok(elapsedMs < 200, `expected bounded parallel execution, took ${elapsedMs}ms`)
  assert.equal(maxInFlight, 4, `expected concurrency capped at 4, got ${maxInFlight}`)
  assert.deepEqual(
    result.map((r) => r.serverId),
    ['s1', 's2', 's3', 's5', 's6'],
  )
  assert.equal(result[1].accessMode, 'read_write')
  for (const id of ids) {
    assert.equal(callCounts.get(id), 1, `expected ${id} to be queried exactly once`)
  }
})

test('createMcpToolsRefresher fetches unique servers once per pass, installs ordered slices, and coalesces bursts', async () => {
  const fetchCalls: string[][] = []
  let releaseFirstFetch: (() => void) | undefined
  let fetchIndex = 0

  const bridge: McpSessionBridge = {
    servers: () => [],
    async toolsForServers(serverIds) {
      fetchCalls.push([...serverIds])
      const callNum = ++fetchIndex
      if (callNum === 1) {
        await new Promise<void>((resolve) => {
          releaseFirstFetch = resolve
        })
      }
      return serverIds.map((id) => ({
        serverId: id,
        serverName: id.toUpperCase(),
        accessMode: 'read_only',
        tools: [{ name: `${id}_v${callNum}` }],
      }))
    },
    callTool: async () => {
      throw new Error('unused')
    },
  }

  const installedA: AuthorizedMcpToolSet[][] = []
  const installedB: AuthorizedMcpToolSet[][] = []
  const installedClosed: AuthorizedMcpToolSet[][] = []
  let closedActive = true

  const refresh = createMcpToolsRefresher({
    getBridge: () => bridge,
    collectTargets: () => [
      {
        serverIds: ['beta', 'alpha'],
        isActive: () => true,
        install: (sets) => installedA.push(sets),
      },
      {
        serverIds: ['alpha', 'gamma', 'alpha'],
        isActive: () => true,
        install: (sets) => installedB.push(sets),
      },
      {
        serverIds: ['gamma'],
        isActive: () => closedActive,
        install: (sets) => installedClosed.push(sets),
      },
    ],
  })

  // Trigger a burst of 4 overlapping refreshes while the first pass is in flight.
  const p1 = refresh()
  const p2 = refresh()
  const p3 = refresh()
  const p4 = refresh()

  // Close the third target while the first pass is in flight.
  closedActive = false
  releaseFirstFetch?.()
  await Promise.all([p1, p2, p3, p4])

  // Burst of 4 calls runs pass 1 + at most 1 coalesced follow-up pass.
  assert.equal(fetchCalls.length, 2)
  assert.deepEqual(fetchCalls[0], ['beta', 'alpha', 'gamma'])
  assert.deepEqual(fetchCalls[1], ['beta', 'alpha', 'gamma'])

  // Session A and B receive their own ordered, deduplicated slices on both passes.
  assert.equal(installedA.length, 2)
  assert.deepEqual(
    installedA[0].map((s) => s.serverId),
    ['beta', 'alpha'],
  )
  assert.deepEqual(
    installedA[1].map((s) => s.tools[0]?.name),
    ['beta_v2', 'alpha_v2'],
  )

  assert.equal(installedB.length, 2)
  assert.deepEqual(
    installedB[0].map((s) => s.serverId),
    ['alpha', 'gamma'],
  )
  assert.deepEqual(
    installedB[1].map((s) => s.tools[0]?.name),
    ['alpha_v2', 'gamma_v2'],
  )

  // Inactive target is never installed into.
  assert.equal(installedClosed.length, 0)
})
