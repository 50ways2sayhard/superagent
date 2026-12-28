// Regression tests for bounded-concurrency integration and plugin lifecycle syncs:
// - IntegrationRegistry.start() parallel plugin startup (< 1,000ms for 4x500ms at concurrency 4)
// - Bounded-wave execution when concurrency < plugin count
// - Hung plugin timeout isolation (healthy peers still reach connected state)
// - Deduplicated vault.summarize calls during PluginDriverManager.sync
// - Serialized overlapping PluginDriverManager.sync calls for the same plugin ID
// - Parallel stop/reload in PluginDriverManager and parallel MCP + plugin sync in IntegrationRegistry
// - Concurrent stdio client closes in McpDriverManager.sync
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { resolve } from 'node:path'
import { McpDriverManager } from '../../src/adapters/sources/mcp/driver.ts'
import { PluginDriverManager } from '../../src/adapters/sources/plugin/driver.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import { MemoryCredentialVault } from '../../src/adapters/vault/index.ts'
import type { IntegrationConfig } from '../../src/domain/integration.ts'
import type { CredentialVault, VaultCredentialSummary } from '../../src/domain/vault.ts'

const FAKE_PLUGIN = resolve(import.meta.dirname, '../support/fake-ext-plugin.mjs')
const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')

function makePluginConfig(
  id: string,
  opts?: {
    enabled?: boolean
    timeoutMs?: number
    initDelayMs?: number
    hangInit?: boolean
    shutdownDelayMs?: number
    pluginName?: string
  },
): IntegrationConfig {
  return {
    id,
    kind: 'plugin',
    name: id,
    enabled: opts?.enabled ?? true,
    settings: {
      command: process.execPath,
      args: [FAKE_PLUGIN],
      ...(opts?.timeoutMs !== undefined ? { timeoutMs: opts.timeoutMs } : {}),
      config: {
        sourceName: `src_${id.replace(/[^a-z0-9]/g, '_')}`,
        pluginName: opts?.pluginName ?? `plugin-${id}`,
        ...(opts?.initDelayMs !== undefined ? { initDelayMs: opts.initDelayMs } : {}),
        ...(opts?.hangInit ? { hangInit: true } : {}),
        ...(opts?.shutdownDelayMs !== undefined ? { shutdownDelayMs: opts.shutdownDelayMs } : {}),
      },
    },
  }
}

test('IntegrationRegistry.start spawns 4 plugins (500ms init each) in under 1,000ms at concurrency 4', async (t) => {
  const configs = ['p1', 'p2', 'p3', 'p4'].map((id) =>
    makePluginConfig(id, { initDelayMs: 500, timeoutMs: 5_000 }),
  )
  const registry = new IntegrationRegistry({
    initial: configs,
    publicUrl: 'http://127.0.0.1:0',
    pluginDriverOpts: { syncConcurrency: 4 },
  })
  t.after(() => registry.close())

  const startedAt = Date.now()
  await registry.start()
  const elapsedMs = Date.now() - startedAt

  // Sequential sum is >= 2,000ms; parallel wave at concurrency 4 must complete in under 1,000ms.
  assert.ok(elapsedMs < 1_000, `expected parallel start < 1000ms, took ${elapsedMs}ms`)
  for (const id of ['p1', 'p2', 'p3', 'p4']) {
    assert.equal(registry.get(id)?.status.state, 'connected')
  }
})

test('PluginDriverManager.sync bounds concurrency into waves when concurrency < plugin count', async (t) => {
  const configs = ['w1', 'w2', 'w3', 'w4'].map((id) =>
    makePluginConfig(id, { initDelayMs: 250, timeoutMs: 5_000 }),
  )
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 2,
  })
  t.after(() => driver.close())

  const startedAt = Date.now()
  await driver.sync(configs)
  const elapsedMs = Date.now() - startedAt

  // 4 plugins x 250ms at concurrency 2 => 2 waves (~500ms), definitely >= 450ms and < 950ms.
  assert.ok(elapsedMs >= 450, `expected >= 2 waves (>= 450ms), took ${elapsedMs}ms`)
  assert.ok(elapsedMs < 950, `expected bounded waves (< 950ms), took ${elapsedMs}ms`)
  for (const id of ['w1', 'w2', 'w3', 'w4']) {
    assert.equal(driver.getStatus(id).state, 'connected')
  }
})

test('PluginDriverManager.sync isolates a hung plugin so healthy peers reach connected state independently', async (t) => {
  const configs = [
    makePluginConfig('hung', { hangInit: true, timeoutMs: 700 }),
    makePluginConfig('ok1', { initDelayMs: 30, timeoutMs: 5_000 }),
    makePluginConfig('ok2', { initDelayMs: 30, timeoutMs: 5_000 }),
    makePluginConfig('ok3', { initDelayMs: 30, timeoutMs: 5_000 }),
  ]
  const connectedAt = new Map<string, number>()
  let hungErroredAt: number | undefined
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 4,
    onStatusChanged: () => {
      const now = Date.now()
      for (const id of ['ok1', 'ok2', 'ok3']) {
        if (!connectedAt.has(id) && driver.getStatus(id).state === 'connected') {
          connectedAt.set(id, now)
        }
      }
      if (hungErroredAt === undefined && driver.getStatus('hung').state === 'error') {
        hungErroredAt = now
      }
    },
  })
  t.after(() => driver.close())

  const startedAt = Date.now()
  await driver.sync(configs)
  const elapsedMs = Date.now() - startedAt

  assert.equal(driver.getStatus('ok1').state, 'connected')
  assert.equal(driver.getStatus('ok2').state, 'connected')
  assert.equal(driver.getStatus('ok3').state, 'connected')
  assert.equal(driver.getStatus('hung').state, 'error')
  assert.match(driver.getStatus('hung').lastError ?? '', /timed out/)
  assert.ok(hungErroredAt !== undefined, 'hung plugin must transition to error')
  for (const id of ['ok1', 'ok2', 'ok3']) {
    const at = connectedAt.get(id)
    assert.ok(at !== undefined, `${id} must have connected`)
    assert.ok(
      at < hungErroredAt,
      `expected ${id} to connect (${at - startedAt}ms) before hung timed out (${hungErroredAt - startedAt}ms)`,
    )
  }
  assert.ok(elapsedMs < 2_500, `expected isolated timeout, took ${elapsedMs}ms`)
})

test('PluginDriverManager.sync calls vault.summarize at most once per spawned plugin and refreshes non-spawned plugins', async (t) => {
  const baseVault = new MemoryCredentialVault()
  await baseVault.set('spawned1', { accessToken: 'tok-1', updatedAt: Date.now() })
  await baseVault.set('spawned2', { accessToken: 'tok-2', updatedAt: Date.now() })
  await baseVault.set('disabled1', { accessToken: 'tok-3', updatedAt: Date.now() })

  const summarizeCalls = new Map<string, number>()
  const countingVault: CredentialVault = {
    backend: baseVault.backend,
    get: (id) => baseVault.get(id),
    set: (id, rec) => baseVault.set(id, rec),
    delete: (id) => baseVault.delete(id),
    has: (id) => baseVault.has(id),
    listIds: () => baseVault.listIds(),
    summarize: async (id): Promise<VaultCredentialSummary> => {
      summarizeCalls.set(id, (summarizeCalls.get(id) ?? 0) + 1)
      return baseVault.summarize(id)
    },
  }

  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    vault: countingVault,
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  const configs = [
    makePluginConfig('spawned1', { timeoutMs: 5_000 }),
    makePluginConfig('spawned2', { timeoutMs: 5_000 }),
    makePluginConfig('disabled1', { enabled: false, timeoutMs: 5_000 }),
  ]

  await driver.sync(configs)

  assert.equal(summarizeCalls.get('spawned1'), 1, 'spawned1 vault.summarize must run once')
  assert.equal(summarizeCalls.get('spawned2'), 1, 'spawned2 vault.summarize must run once')
  assert.equal(summarizeCalls.get('disabled1'), 1, 'disabled1 vault.summarize must still run once')
  assert.equal(driver.getStatus('spawned1').vault?.configured, true)
  assert.equal(driver.getStatus('spawned2').vault?.configured, true)
  assert.equal(driver.getStatus('disabled1').vault?.configured, true)
})

test('PluginDriverManager serializes overlapping sync calls targeting the same plugin ID', async (t) => {
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  const v1 = makePluginConfig('same', { initDelayMs: 200, timeoutMs: 5_000, pluginName: 'v1' })
  const v2 = makePluginConfig('same', { initDelayMs: 50, timeoutMs: 5_000, pluginName: 'v2' })
  const disabled = makePluginConfig('same', { enabled: false, timeoutMs: 5_000, pluginName: 'v2' })

  // Fire overlapping sync calls without awaiting between them.
  const p1 = driver.sync([v1])
  const p2 = driver.sync([v2])
  const p3 = driver.sync([disabled])
  await Promise.all([p1, p2, p3])

  assert.equal(driver.getStatus('same').state, 'disabled')

  // Re-enable with v2 and confirm it settles cleanly to v2.
  const p4 = driver.sync([v1])
  const p5 = driver.sync([v2])
  await Promise.all([p4, p5])

  assert.equal(driver.getStatus('same').state, 'connected')
  assert.equal(driver.getStatus('same').pluginMeta?.name, 'v2')
})

test('PluginDriverManager stops and reloads multiple plugin instances concurrently', async (t) => {
  const configs = ['s1', 's2', 's3'].map((id) =>
    makePluginConfig(id, { shutdownDelayMs: 250, timeoutMs: 5_000, pluginName: 'shared-plugin' }),
  )
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  await driver.sync(configs)

  const stopStart = Date.now()
  const stopped = await driver.stopPluginInstances('shared-plugin', [])
  const stopElapsed = Date.now() - stopStart

  assert.deepEqual(stopped.sort(), ['s1', 's2', 's3'])
  // Sequential sum is >= 750ms; parallel stop should finish well under 600ms.
  assert.ok(
    stopElapsed < 600,
    `expected parallel stopPluginInstances < 600ms, took ${stopElapsed}ms`,
  )

  // Re-sync and test reloadPluginInstances parallel stop + spawn.
  await driver.sync(configs)
  const reloadStart = Date.now()
  const reloaded = await driver.reloadPluginInstances('shared-plugin', [], configs)
  const reloadElapsed = Date.now() - reloadStart

  assert.deepEqual(reloaded.sort(), ['s1', 's2', 's3'])
  assert.ok(
    reloadElapsed < 650,
    `expected parallel reloadPluginInstances < 650ms, took ${reloadElapsed}ms`,
  )
  for (const id of ['s1', 's2', 's3']) {
    assert.equal(driver.getStatus(id).state, 'connected')
  }
})

test('IntegrationRegistry.syncNow runs MCP tool refresh and plugin resetAndSync in parallel', async (t) => {
  const srv = createServer((req, res) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8')
      const body = raw ? JSON.parse(raw) : {}
      if (body.method === 'initialize') {
        res.writeHead(200, { 'content-type': 'application/json' })
        res.end(
          JSON.stringify({
            jsonrpc: '2.0',
            id: body.id,
            result: {
              protocolVersion: '2025-03-26',
              serverInfo: { name: 'slow-mcp', version: '1' },
            },
          }),
        )
        return
      }
      if (body.method === 'notifications/initialized') {
        res.writeHead(202).end()
        return
      }
      if (body.method === 'tools/list') {
        setTimeout(() => {
          res.writeHead(200, { 'content-type': 'application/json' })
          res.end(
            JSON.stringify({
              jsonrpc: '2.0',
              id: body.id,
              result: { tools: [{ name: 'ping', inputSchema: { type: 'object' } }] },
            }),
          )
        }, 300)
        return
      }
      res.writeHead(404).end()
    })
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  t.after(() => new Promise<void>((r) => srv.close(() => r())))
  const url = `http://127.0.0.1:${(srv.address() as AddressInfo).port}/mcp`

  const mcpCfg: IntegrationConfig = {
    id: 'slow-mcp',
    kind: 'mcp',
    name: 'Slow MCP',
    enabled: true,
    settings: { transport: 'http', url, accessMode: 'read_only', timeoutMs: 5_000 },
  }
  const pluginCfg: IntegrationConfig = {
    id: 'slow-plugin',
    kind: 'plugin',
    name: 'Slow Plugin',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [FAKE_PLUGIN],
      timeoutMs: 5_000,
      config: {
        sourceName: 'src_slow_plugin',
        pluginName: 'plugin-slow-plugin',
        initDelayMs: 300,
        emitOnInit: [
          { method: 'status/update', params: { state: 'auth_required', detail: 'reauth' } },
        ],
      },
    },
  }

  let notifications = 0
  const registry = new IntegrationRegistry({
    initial: [mcpCfg, pluginCfg],
    publicUrl: 'http://127.0.0.1:0',
    pluginDriverOpts: { syncConcurrency: 4 },
  })
  registry.subscribeChanged(() => {
    notifications += 1
  })
  t.after(() => registry.close())

  await registry.start()
  // Warm MCP session so syncNow only pays the 300ms tools/list delay, and wait briefly for auth_required notification.
  await registry.listMcpTools('slow-mcp')
  for (let i = 0; i < 20 && registry.get('slow-plugin')?.status.state !== 'auth_required'; i += 1) {
    await new Promise((r) => setTimeout(r, 15))
  }
  assert.equal(registry.get('slow-plugin')?.status.state, 'auth_required')

  const beforeNotifications = notifications
  const startedAt = Date.now()
  const res = await registry.syncNow()
  const elapsedMs = Date.now() - startedAt

  assert.equal(res.ok, true)
  assert.deepEqual(res.refreshed, ['slow-mcp'])
  // Sequential sum is >= 600ms (300ms MCP listTools + 300ms plugin init); parallel must finish < 550ms.
  assert.ok(elapsedMs < 550, `expected parallel syncNow < 550ms, took ${elapsedMs}ms`)
  assert.ok(notifications > beforeNotifications, 'syncNow must emit status change notification')
})

test('McpDriverManager.sync closes multiple removed stdio clients concurrently', async (t) => {
  const mgr = new McpDriverManager({ syncConcurrency: 4 })
  t.after(() => mgr.close())

  const configs: IntegrationConfig[] = ['m1', 'm2', 'm3'].map((id) => ({
    id,
    kind: 'mcp',
    name: id,
    enabled: true,
    settings: {
      transport: 'stdio',
      command: process.execPath,
      args: [FAKE_MCP],
      env: { FAKE_MCP_SIGTERM_DELAY_MS: '300' },
      accessMode: 'read_only',
      timeoutMs: 5_000,
    },
  }))

  await mgr.sync(configs)
  // Spawn all 3 stdio MCP client processes in parallel.
  await Promise.all(configs.map((c) => mgr.listTools(c.id)))

  const startedAt = Date.now()
  await mgr.sync([])
  const elapsedMs = Date.now() - startedAt

  // Sequential sum of 3x300ms SIGTERM exit delays is >= 900ms; concurrent close must finish well under 750ms.
  assert.ok(elapsedMs < 750, `expected concurrent MCP close < 750ms, took ${elapsedMs}ms`)
  for (const id of ['m1', 'm2', 'm3']) {
    assert.equal(mgr.getStatus(id).state, 'disabled')
  }
})
