// Regression tests for bounded-concurrency integration and plugin lifecycle syncs:
// - IntegrationRegistry.start() parallel plugin startup (direct peak concurrency + relaxed wall-clock bound)
// - Bounded-wave execution when concurrency < plugin count (direct maxConcurrent === 2 assertion)
// - Hung plugin timeout isolation (healthy peers still reach connected state)
// - Deduplicated vault.summarize calls during PluginDriverManager.sync
// - Serialized overlapping PluginDriverManager.sync and logoutAuth calls for the same plugin ID
// - Parallel stop/reload in PluginDriverManager and parallel MCP + plugin sync in IntegrationRegistry
// - Concurrent stdio client closes in McpDriverManager.sync
// - PluginDriverManager.close() / McpDriverManager.close() draining in-flight stops and syncQueue without leaking children
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  appendFileSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { McpDriverManager } from '../../src/adapters/sources/mcp/driver.ts'
import { PluginDriverManager } from '../../src/adapters/sources/plugin/driver.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import {
  EncryptedFileVault,
  FallbackCredentialVault,
  MacKeychainVault,
  MemoryCredentialVault,
} from '../../src/adapters/vault/index.ts'
import type { IntegrationConfig } from '../../src/domain/integration.ts'
import type { CredentialVault, VaultCredentialSummary } from '../../src/domain/vault.ts'

const FAKE_PLUGIN = resolve(import.meta.dirname, '../support/fake-ext-plugin.mjs')
const FAKE_MCP = resolve(import.meta.dirname, '../support/fake-mcp-server.mjs')

interface ConcurrencyEvent {
  phase: string
  id: string
  pid?: number
  event: 'enter' | 'exit'
  at: number
}

function makeTempLogFile(t: { after: (fn: () => void) => void }, name = 'events.ndjson'): string {
  const dir = mkdtempSync(join(tmpdir(), 'sa-sync-conc-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return join(dir, name)
}

function readConcurrencyEvents(logFile: string, phase?: string): ConcurrencyEvent[] {
  if (!existsSync(logFile)) return []
  return readFileSync(logFile, 'utf8')
    .split('\n')
    .map((line) => line.trim())
    .filter(Boolean)
    .map((line) => JSON.parse(line) as ConcurrencyEvent)
    .filter((ev) => (phase ? ev.phase === phase : true))
}

function measurePeakConcurrency(
  logFile: string,
  phase?: string,
): { maxConcurrent: number; enters: number; exits: number } {
  const events = readConcurrencyEvents(logFile, phase)
  let active = 0
  let maxConcurrent = 0
  let enters = 0
  let exits = 0
  for (const ev of events) {
    if (ev.event === 'enter') {
      active += 1
      enters += 1
      if (active > maxConcurrent) maxConcurrent = active
    } else if (ev.event === 'exit') {
      active -= 1
      exits += 1
    }
  }
  return { maxConcurrent, enters, exits }
}

function makePluginConfig(
  id: string,
  opts?: {
    enabled?: boolean
    timeoutMs?: number
    initDelayMs?: number
    hangInit?: boolean
    shutdownDelayMs?: number
    pluginName?: string
    concurrencyLogFile?: string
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
        ...(opts?.concurrencyLogFile ? { concurrencyLogFile: opts.concurrencyLogFile } : {}),
      },
    },
  }
}

test('IntegrationRegistry.start spawns 4 plugins concurrently at concurrency 4', async (t) => {
  const logFile = makeTempLogFile(t)
  const configs = ['p1', 'p2', 'p3', 'p4'].map((id) =>
    makePluginConfig(id, { initDelayMs: 300, timeoutMs: 5_000, concurrencyLogFile: logFile }),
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

  const peak = measurePeakConcurrency(logFile, 'init')
  assert.equal(peak.enters, 4)
  assert.equal(peak.exits, 4)
  assert.equal(
    peak.maxConcurrent,
    4,
    `expected peak init concurrency of 4, measured ${peak.maxConcurrent}`,
  )
  // Peak concurrency is directly asserted above; generous wall-clock ceiling avoids CI load flakes while catching hangs.
  assert.ok(elapsedMs < 2_500, `expected parallel start < 2500ms, took ${elapsedMs}ms`)
  for (const id of ['p1', 'p2', 'p3', 'p4']) {
    assert.equal(registry.get(id)?.status.state, 'connected')
  }
})

test('PluginDriverManager.sync bounds peak concurrency to 2 when concurrency < plugin count', async (t) => {
  const logFile = makeTempLogFile(t)
  const configs = ['w1', 'w2', 'w3', 'w4'].map((id) =>
    makePluginConfig(id, { initDelayMs: 200, timeoutMs: 5_000, concurrencyLogFile: logFile }),
  )
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 2,
  })
  t.after(() => driver.close())

  const startedAt = Date.now()
  await driver.sync(configs)
  const elapsedMs = Date.now() - startedAt

  const peak = measurePeakConcurrency(logFile, 'init')
  assert.equal(peak.enters, 4)
  assert.equal(peak.exits, 4)
  assert.equal(
    peak.maxConcurrent,
    2,
    `expected bounded peak concurrency of 2, measured ${peak.maxConcurrent}`,
  )
  assert.ok(elapsedMs < 2_500, `expected bounded waves < 2500ms, took ${elapsedMs}ms`)
  for (const id of ['w1', 'w2', 'w3', 'w4']) {
    assert.equal(driver.getStatus(id).state, 'connected')
  }
})

test('PluginDriverManager.sync isolates a hung plugin so healthy peers reach connected state independently', async (t) => {
  const configs = [
    makePluginConfig('hung', { hangInit: true, timeoutMs: 450 }),
    makePluginConfig('ok1', { initDelayMs: 20, timeoutMs: 5_000 }),
    makePluginConfig('ok2', { initDelayMs: 20, timeoutMs: 5_000 }),
    makePluginConfig('ok3', { initDelayMs: 20, timeoutMs: 5_000 }),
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
  assert.ok(elapsedMs < 3_000, `expected isolated timeout < 3000ms, took ${elapsedMs}ms`)
})

test('PluginDriverManager.sync derives summaries in memory for spawned plugins (1 vault.get, 0 vault.summarize) and refreshes disabled plugins', async (t) => {
  const baseVault = new MemoryCredentialVault()
  const now = Date.now()
  await baseVault.set('spawned1', {
    accessToken: 'tok-1',
    refreshToken: 'ref-1',
    accountLabel: 'Account 1',
    updatedAt: now,
  })
  await baseVault.set('spawned2', { accessToken: 'tok-2', updatedAt: now })
  await baseVault.set('disabled1', { accessToken: 'tok-3', updatedAt: now })

  const getCalls = new Map<string, number>()
  const summarizeCalls = new Map<string, number>()
  const countingVault: CredentialVault = {
    get backend() {
      return baseVault.backend
    },
    get: async (id) => {
      getCalls.set(id, (getCalls.get(id) ?? 0) + 1)
      return baseVault.get(id)
    },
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

  assert.equal(getCalls.get('spawned1'), 1, 'spawned1 vault.get must run once')
  assert.equal(getCalls.get('spawned2'), 1, 'spawned2 vault.get must run once')
  assert.equal(getCalls.get('disabled1') ?? 0, 0, 'disabled1 vault.get must not run')
  assert.equal(
    summarizeCalls.get('spawned1') ?? 0,
    0,
    'spawned1 vault.summarize must not run (derived from vault.get record)',
  )
  assert.equal(
    summarizeCalls.get('spawned2') ?? 0,
    0,
    'spawned2 vault.summarize must not run (derived from vault.get record)',
  )
  assert.equal(summarizeCalls.get('disabled1'), 1, 'disabled1 vault.summarize must still run once')
  assert.deepEqual(driver.getStatus('spawned1').vault, {
    configured: true,
    backend: 'memory',
    hasRefreshToken: true,
    accountLabel: 'Account 1',
    updatedAt: now,
  })
  assert.equal(driver.getStatus('spawned2').vault?.configured, true)
  assert.equal(driver.getStatus('disabled1').vault?.configured, true)
})

test('PluginDriverManager derives summaries in memory on token refresh, rename, and FallbackCredentialVault failover without calling vault.summarize', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-vault-driver-fb-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))

  const failingKeychain = new MacKeychainVault({
    vaultDir: dir,
    execSecurity: async () => ({
      exitCode: 36,
      stdout: '',
      stderr: 'errSecInteractionNotAllowed',
    }),
  })
  const fallbackVault = new FallbackCredentialVault(
    failingKeychain,
    new EncryptedFileVault({ vaultDir: dir }),
  )

  const counts = { get: 0, set: 0, delete: 0, summarize: 0 }
  const countingVault: CredentialVault = {
    get backend() {
      return fallbackVault.backend
    },
    get: async (id) => {
      counts.get += 1
      return fallbackVault.get(id)
    },
    set: async (id, rec) => {
      counts.set += 1
      return fallbackVault.set(id, rec)
    },
    delete: async (id) => {
      counts.delete += 1
      return fallbackVault.delete(id)
    },
    has: (id) => fallbackVault.has(id),
    listIds: () => fallbackVault.listIds(),
    summarize: async (id, now) => {
      counts.summarize += 1
      return fallbackVault.summarize(id, now)
    },
  }

  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    vault: countingVault,
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  // Spawn a plugin that emits auth/tokens_refreshed on init; initial vault.get triggers keychain->file fallback.
  const cfg: IntegrationConfig = {
    id: 'oauth-a',
    kind: 'plugin',
    name: 'oauth-a',
    enabled: true,
    settings: {
      command: process.execPath,
      args: [FAKE_PLUGIN],
      timeoutMs: 5_000,
      config: {
        sourceName: 'src_oauth_a',
        pluginName: 'plugin-oauth-a',
        emitOnInit: [
          {
            method: 'auth/tokens_refreshed',
            params: {
              credentials: {
                accessToken: 'fresh-tok',
                refreshToken: 'fresh-ref',
                accountLabel: 'Refreshed User',
              },
            },
          },
        ],
      },
    },
  }

  await driver.sync([cfg])
  for (let i = 0; i < 40 && !driver.getStatus('oauth-a').vault?.configured; i += 1) {
    await new Promise((r) => setTimeout(r, 15))
  }

  assert.equal(counts.summarize, 0, 'startup and token refresh must not call vault.summarize')
  assert.equal(driver.getStatus('oauth-a').vault?.configured, true)
  assert.equal(
    driver.getStatus('oauth-a').vault?.backend,
    'file',
    'derived summary must reflect post-failover backend',
  )
  assert.equal(driver.getStatus('oauth-a').vault?.accountLabel, 'Refreshed User')
  assert.equal(driver.getStatus('oauth-a').vault?.hasRefreshToken, true)

  // Rename credentials and verify summary is derived without vault.summarize.
  await driver.renameVaultCredentials('oauth-a', 'oauth-b')
  assert.equal(counts.summarize, 0, 'renameVaultCredentials must not call vault.summarize')
  assert.equal(driver.getStatus('oauth-a').vault, undefined)
  assert.equal((await fallbackVault.get('oauth-b'))?.accessToken, 'fresh-tok')
})

test('PluginDriverManager serializes overlapping sync calls targeting the same plugin ID', async (t) => {
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  const v1 = makePluginConfig('same', { initDelayMs: 120, timeoutMs: 5_000, pluginName: 'v1' })
  const v2 = makePluginConfig('same', { initDelayMs: 30, timeoutMs: 5_000, pluginName: 'v2' })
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
  const logFile = makeTempLogFile(t)
  const configs = ['s1', 's2', 's3'].map((id) =>
    makePluginConfig(id, {
      shutdownDelayMs: 200,
      timeoutMs: 5_000,
      pluginName: 'shared-plugin',
      concurrencyLogFile: logFile,
    }),
  )
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  await driver.sync(configs)
  writeFileSync(logFile, '', 'utf8')

  const stopStart = Date.now()
  const stopped = await driver.stopPluginInstances('shared-plugin', [])
  const stopElapsed = Date.now() - stopStart

  assert.deepEqual(stopped.sort(), ['s1', 's2', 's3'])
  const stopPeak = measurePeakConcurrency(logFile, 'shutdown')
  assert.equal(stopPeak.enters, 3)
  assert.equal(stopPeak.exits, 3)
  assert.equal(
    stopPeak.maxConcurrent,
    3,
    `expected peak shutdown concurrency of 3 in stopPluginInstances, measured ${stopPeak.maxConcurrent}`,
  )
  assert.ok(
    stopElapsed < 2_500,
    `expected parallel stopPluginInstances < 2500ms, took ${stopElapsed}ms`,
  )

  // Re-sync and test reloadPluginInstances parallel stop + spawn.
  await driver.sync(configs)
  writeFileSync(logFile, '', 'utf8')

  const reloadStart = Date.now()
  const reloaded = await driver.reloadPluginInstances('shared-plugin', [], configs)
  const reloadElapsed = Date.now() - reloadStart

  assert.deepEqual(reloaded.sort(), ['s1', 's2', 's3'])
  const reloadStopPeak = measurePeakConcurrency(logFile, 'shutdown')
  assert.equal(reloadStopPeak.enters, 3)
  assert.equal(reloadStopPeak.exits, 3)
  assert.equal(
    reloadStopPeak.maxConcurrent,
    3,
    `expected peak shutdown concurrency of 3 in reloadPluginInstances, measured ${reloadStopPeak.maxConcurrent}`,
  )
  assert.ok(
    reloadElapsed < 2_500,
    `expected parallel reloadPluginInstances < 2500ms, took ${reloadElapsed}ms`,
  )
  for (const id of ['s1', 's2', 's3']) {
    assert.equal(driver.getStatus(id).state, 'connected')
  }
})

test('IntegrationRegistry.syncNow runs MCP tool refresh and plugin resetAndSync in parallel', async (t) => {
  const logFile = makeTempLogFile(t)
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
        appendFileSync(
          logFile,
          `${JSON.stringify({ phase: 'mcp_tools_list', id: 'slow-mcp', event: 'enter', at: Date.now() })}\n`,
          'utf8',
        )
        setTimeout(() => {
          appendFileSync(
            logFile,
            `${JSON.stringify({ phase: 'mcp_tools_list', id: 'slow-mcp', event: 'exit', at: Date.now() })}\n`,
            'utf8',
          )
          res.writeHead(200, { 'content-type': 'application/json' })
          res.end(
            JSON.stringify({
              jsonrpc: '2.0',
              id: body.id,
              result: { tools: [{ name: 'ping', inputSchema: { type: 'object' } }] },
            }),
          )
        }, 200)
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
        initDelayMs: 200,
        concurrencyLogFile: logFile,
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

  writeFileSync(logFile, '', 'utf8')
  const beforeNotifications = notifications
  const startedAt = Date.now()
  const res = await registry.syncNow()
  const elapsedMs = Date.now() - startedAt

  assert.equal(res.ok, true)
  assert.deepEqual(res.refreshed, ['slow-mcp'])
  const overlapPeak = measurePeakConcurrency(logFile)
  assert.equal(
    overlapPeak.maxConcurrent,
    2,
    `expected MCP tools/list and plugin resetAndSync to overlap (peak 2), measured ${overlapPeak.maxConcurrent}`,
  )
  assert.ok(elapsedMs < 2_500, `expected parallel syncNow < 2500ms, took ${elapsedMs}ms`)
  assert.ok(notifications > beforeNotifications, 'syncNow must emit status change notification')
})

test('McpDriverManager.sync closes multiple removed stdio clients concurrently', async (t) => {
  const logFile = makeTempLogFile(t)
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
      env: {
        FAKE_MCP_ID: id,
        FAKE_MCP_SIGTERM_DELAY_MS: '200',
        FAKE_MCP_CONCURRENCY_LOG_FILE: logFile,
      },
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

  const peak = measurePeakConcurrency(logFile, 'sigterm')
  assert.equal(peak.enters, 3)
  assert.equal(peak.exits, 3)
  assert.equal(
    peak.maxConcurrent,
    3,
    `expected peak concurrent MCP closes of 3, measured ${peak.maxConcurrent}`,
  )
  assert.ok(elapsedMs < 2_500, `expected concurrent MCP close < 2500ms, took ${elapsedMs}ms`)
  for (const id of ['m1', 'm2', 'm3']) {
    assert.equal(mgr.getStatus(id).state, 'disabled')
  }
})

test('PluginDriverManager.close waits for in-flight stopEntry and syncQueue without leaking children or spawning after close', async (t) => {
  const logFile = makeTempLogFile(t)
  const configs = [
    makePluginConfig('c1', {
      shutdownDelayMs: 200,
      timeoutMs: 5_000,
      pluginName: 'close-race-plugin',
      concurrencyLogFile: logFile,
    }),
  ]
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  await driver.sync(configs)
  const initEventsBefore = readConcurrencyEvents(logFile, 'init')
  assert.equal(initEventsBefore.length, 2)
  const childPid = initEventsBefore[0]?.pid
  assert.ok(typeof childPid === 'number' && childPid > 0)

  // Start stopping via sync([]), then enqueue reloadPluginInstances and resetAndSync while stopEntry is mid-flight.
  const stopSync = driver.sync([])
  const queuedReload = driver.reloadPluginInstances('close-race-plugin', [], configs)
  const queuedReset = driver.resetAndSync('c1', configs)

  // Wait briefly so stopEntry has cleared entry.client and sent shutdown to the child.
  await new Promise((r) => setTimeout(r, 40))

  // close() must wait for the in-flight stopEntry AND unwind queued operations without spawning new children.
  await driver.close()

  const shutdownPeak = measurePeakConcurrency(logFile, 'shutdown')
  assert.equal(shutdownPeak.enters, 1, 'shutdown must have started')
  assert.equal(shutdownPeak.exits, 1, 'close() must not return before child shutdown finishes')

  // Queued reloadPluginInstances and resetAndSync must not have spawned any new plugin after close().
  const initPeakAfter = measurePeakConcurrency(logFile, 'init')
  assert.equal(initPeakAfter.enters, 1, 'no new plugin must spawn after close()')

  // Wait for queued promises to settle cleanly.
  const [, reloaded] = await Promise.all([stopSync, queuedReload, queuedReset])
  assert.deepEqual(reloaded, [])
})

test('McpDriverManager.close waits for in-flight and queued clientsToClose from sync', async (t) => {
  const logFile = makeTempLogFile(t)
  // syncConcurrency=1 ensures clients m2 and m3 are queued behind m1 when close() is called mid-sync.
  const mgr = new McpDriverManager({ syncConcurrency: 1 })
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
      env: {
        FAKE_MCP_ID: id,
        FAKE_MCP_SIGTERM_DELAY_MS: '200',
        FAKE_MCP_CONCURRENCY_LOG_FILE: logFile,
      },
      accessMode: 'read_only',
      timeoutMs: 5_000,
    },
  }))

  await mgr.sync(configs)
  await Promise.all(configs.map((c) => mgr.listTools(c.id)))

  const syncRemoval = mgr.sync([])
  await new Promise((r) => setTimeout(r, 40))
  await mgr.close()

  const peak = measurePeakConcurrency(logFile, 'sigterm')
  assert.equal(
    peak.enters,
    3,
    'all 3 MCP clients must have received SIGTERM before close() returns',
  )
  assert.equal(peak.exits, 3, 'all 3 MCP clients must have exited before close() returns')
  await syncRemoval
})

test('PluginDriverManager.logoutAuth serializes cleanly with overlapping sync calls', async (t) => {
  const vault = new MemoryCredentialVault()
  await vault.set('auth1', { accessToken: 'secret-tok', updatedAt: Date.now() })
  const driver = new PluginDriverManager({
    publicUrl: 'http://127.0.0.1:0',
    vault,
    syncConcurrency: 4,
  })
  t.after(() => driver.close())

  const enabled = makePluginConfig('auth1', { initDelayMs: 20, timeoutMs: 250 })
  const disabled = makePluginConfig('auth1', { enabled: false, timeoutMs: 250 })

  await driver.sync([enabled])
  const [logoutRes] = await Promise.all([driver.logoutAuth('auth1'), driver.sync([disabled])])

  assert.equal(logoutRes.ok, true)
  assert.equal(logoutRes.cleared, true)
  assert.equal(driver.getStatus('auth1').state, 'disabled')
})
