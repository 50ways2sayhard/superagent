// Unit tests for local plugin manifest discovery (`<hubDir>/plugins/<id>/plugin.yaml`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join, resolve } from 'node:path'
import {
  discoverInstalledPlugins,
  discoverInstalledPluginsAsync,
  loadPluginManifest,
  loadPluginManifestAsync,
  readPluginInstallMetadata,
  readPluginInstallMetadataAsync,
} from '../../src/adapters/sources/plugin/discovery.ts'
import { IntegrationRegistry } from '../../src/adapters/sources/registry.ts'
import type { InstalledPluginManifest } from '../../src/domain/integration.ts'
import { tempDir } from '../support/tmp.ts'

test('discoverInstalledPlugins returns empty list when directory is missing or omitted', () => {
  assert.deepEqual(discoverInstalledPlugins(undefined), [])
  assert.deepEqual(discoverInstalledPlugins(join(tempDir('sa-no-plugins-'), 'missing')), [])
})

test('discoverInstalledPlugins parses valid manifests, expands ./ and ~, parses configSchema, and skips malformed ones', () => {
  const root = tempDir('sa-plugins-')
  const goodDir = join(root, 'mail-bridge')
  const badDir = join(root, 'broken')
  const emptyDir = join(root, 'no-manifest')
  mkdirSync(goodDir, { recursive: true })
  mkdirSync(badDir, { recursive: true })
  mkdirSync(emptyDir, { recursive: true })

  writeFileSync(
    join(goodDir, 'plugin.yaml'),
    `
id: mail-bridge
name: Mail Bridge
version: 1.2.0
description: Forward GitLab emails as notices
sourceName: mailbridge
humanChannel: false
display:
  label: 邮件桥
  avatar: lucide:mail
  accentColor: "#FC6D26"
entry:
  command: ./bin/runner.mjs
  args:
    - --state
    - ~/mail-state
    - ./config.json
  env:
    LOG_LEVEL: info
capabilities:
  channel: false
  notices: true
  webhookTransform: false
  auth: true
configSchema:
  - key: imapHost
    label: IMAP Host
    type: string
    required: true
    placeholder: imap.example.com
  - key: imapPassword
    label: IMAP Password
    type: secret
    required: true
  - key: pollSec
    label: Poll Interval (s)
    type: number
    defaultValue: 30
    section: advanced
  - key: mode
    label: Mode
    type: enum
    options:
      - value: idle
        label: IDLE
      - value: poll
        label: Poll
`,
    'utf8',
  )

  writeFileSync(join(badDir, 'plugin.yaml'), 'id: [unclosed', 'utf8')

  const logs: Array<Record<string, unknown>> = []
  const found = discoverInstalledPlugins(root, (e) => logs.push(e))
  assert.equal(found.length, 1)
  const p = found[0]
  assert.equal(p.id, 'mail-bridge')
  assert.equal(p.name, 'Mail Bridge')
  assert.equal(p.version, '1.2.0')
  assert.equal(p.sourceName, 'mailbridge')
  assert.equal(p.humanChannel, false)
  assert.deepEqual(p.display, { label: '邮件桥', avatar: 'lucide:mail', accentColor: '#FC6D26' })
  assert.equal(p.entry.command, resolve(goodDir, './bin/runner.mjs'))
  assert.deepEqual(p.entry.args, [
    '--state',
    join(homedir(), 'mail-state'),
    resolve(goodDir, './config.json'),
  ])
  assert.deepEqual(p.entry.env, { LOG_LEVEL: 'info' })
  assert.deepEqual(p.capabilities, {
    channel: false,
    notices: true,
    webhookTransform: false,
    auth: true,
  })
  assert.equal(p.configSchema?.length, 4)
  assert.equal(p.configSchema?.[1].type, 'secret')
  assert.equal(p.configSchema?.[2].section, 'advanced')
  assert.equal(p.configSchema?.[3].options?.[0].label, 'IDLE')
  assert.equal(p.dir, goodDir)

  assert.equal(logs.length, 1)
  assert.equal(logs[0].kind, 'plugin.manifest_error')
  assert.equal(logs[0].dir, badDir)
})

test('discoverInstalledPluginsAsync matches sync output and logs identical manifest errors', async () => {
  assert.deepEqual(await discoverInstalledPluginsAsync(undefined), [])
  assert.deepEqual(
    await discoverInstalledPluginsAsync(join(tempDir('sa-no-plugins-async-'), 'missing')),
    [],
  )

  const root = tempDir('sa-plugins-async-')
  const goodDir = join(root, 'mail-bridge')
  const badDir = join(root, 'broken')
  const emptyDir = join(root, 'no-manifest')
  mkdirSync(goodDir, { recursive: true })
  mkdirSync(badDir, { recursive: true })
  mkdirSync(emptyDir, { recursive: true })

  writeFileSync(
    join(goodDir, 'plugin.yml'),
    `id: mail-bridge
name: Mail Bridge
version: 1.2.0
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )
  writeFileSync(join(badDir, 'plugin.yaml'), 'id: [unclosed', 'utf8')

  const syncLogs: Array<Record<string, unknown>> = []
  const asyncLogs: Array<Record<string, unknown>> = []
  const syncFound = discoverInstalledPlugins(root, (e) => syncLogs.push(e))
  const asyncFound = await discoverInstalledPluginsAsync(root, (e) => asyncLogs.push(e))

  assert.deepEqual(asyncFound, syncFound)
  assert.deepEqual(asyncLogs, syncLogs)
})

function writeMinimalPlugin(root: string, id: string, version = '1.0.0'): string {
  const dir = join(root, id)
  mkdirSync(dir, { recursive: true })
  writeFileSync(join(dir, 'index.mjs'), '// noop\n', 'utf8')
  writeFileSync(
    join(dir, 'plugin.yaml'),
    `id: ${id}
name: Plugin ${id}
version: ${version}
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )
  return dir
}

test('IntegrationRegistry.installedPlugins caches results, returns shallow copies, and refreshes after TTL', async (t) => {
  const pluginsDir = tempDir('sa-registry-cache-')
  writeMinimalPlugin(pluginsDir, 'alpha', '1.0.0')

  let currentTime = 1_000
  let calls = 0
  const registry = new IntegrationRegistry({
    publicUrl: 'http://127.0.0.1:0',
    pluginsDir,
    pluginDiscoveryCacheTtlMs: 5_000,
    now: () => currentTime,
    discoverPlugins: async (dir, log) => {
      calls += 1
      return discoverInstalledPluginsAsync(dir, log)
    },
  })
  t.after(() => registry.close())

  const first = await registry.installedPlugins()
  assert.equal(calls, 1)
  assert.deepEqual(
    first.map((p) => p.id),
    ['alpha'],
  )

  // Mutating the returned array must not corrupt the cache.
  first.push({
    id: 'mutated',
    name: 'Mutated',
    entry: { command: 'node' },
    dir: pluginsDir,
  })

  // Updating an existing plugin.yaml in-place within TTL still returns cached result.
  writeMinimalPlugin(pluginsDir, 'alpha', '2.0.0')
  currentTime += 4_999
  const second = await registry.installedPlugins()
  assert.equal(calls, 1)
  assert.equal(second[0].version, '1.0.0')

  // Advancing clock to/past TTL triggers a fresh discovery scan.
  currentTime += 1
  const third = await registry.installedPlugins()
  assert.equal(calls, 2)
  assert.equal(third[0].version, '2.0.0')

  // Dropping a brand-new plugin directory under pluginsDir is discovered live without waiting for TTL.
  writeMinimalPlugin(pluginsDir, 'beta', '1.0.0')
  const fourth = await registry.installedPlugins()
  assert.equal(calls, 3)
  assert.deepEqual(
    fourth.map((p) => p.id),
    ['alpha', 'beta'],
  )
})

test('IntegrationRegistry.installedPlugins deduplicates concurrent scans and does not cache rejections', async (t) => {
  let calls = 0
  let resolveFirst!: (value: InstalledPluginManifest[]) => void
  let rejectSecond!: (err: Error) => void

  const registry = new IntegrationRegistry({
    publicUrl: 'http://127.0.0.1:0',
    pluginDiscoveryCacheTtlMs: 15_000,
    discoverPlugins: () => {
      calls += 1
      if (calls === 1) {
        return new Promise<InstalledPluginManifest[]>((resolvePromise) => {
          resolveFirst = resolvePromise
        })
      }
      if (calls === 2) {
        return new Promise<InstalledPluginManifest[]>((_resolvePromise, rejectPromise) => {
          rejectSecond = rejectPromise
        })
      }
      return Promise.resolve([
        { id: 'recovered', name: 'Recovered', entry: { command: 'node' }, dir: '/tmp/recovered' },
      ])
    },
  })
  t.after(() => registry.close())

  const p1 = registry.installedPlugins()
  const p2 = registry.installedPlugins()
  const p3 = registry.installedPlugins()
  assert.equal(calls, 1)

  resolveFirst([{ id: 'shared', name: 'Shared', entry: { command: 'node' }, dir: '/tmp/shared' }])
  const [r1, r2, r3] = await Promise.all([p1, p2, p3])
  assert.notEqual(r1, r2)
  assert.deepEqual(r1, r2)
  assert.deepEqual(r2, r3)

  // Force invalidation, then reject the next discovery scan.
  await registry.syncNow()
  const failedCall = registry.installedPlugins()
  assert.equal(calls, 2)
  rejectSecond(new Error('transient EIO'))
  await assert.rejects(failedCall, /transient EIO/)

  // Next call should retry and recover cleanly because rejections are never cached.
  const recovered = await registry.installedPlugins()
  assert.equal(calls, 3)
  assert.deepEqual(
    recovered.map((p) => p.id),
    ['recovered'],
  )
})

test('IntegrationRegistry.installedPlugins guards in-flight scans with generation counter and invalidates on mutations', async (t) => {
  const pluginsDir = tempDir('sa-registry-invalidate-')
  writeMinimalPlugin(pluginsDir, 'alpha', '1.0.0')

  let calls = 0
  let releaseStaleScan: ((value: InstalledPluginManifest[]) => void) | undefined
  let markFirstScanStarted!: () => void
  const firstScanStarted = new Promise<void>((resolvePromise) => {
    markFirstScanStarted = resolvePromise
  })

  const registry = new IntegrationRegistry({
    publicUrl: 'http://127.0.0.1:0',
    pluginsDir,
    pluginDiscoveryCacheTtlMs: 60_000,
    discoverPlugins: async (dir, log) => {
      calls += 1
      if (calls === 1) {
        markFirstScanStarted()
        return new Promise<InstalledPluginManifest[]>((resolvePromise) => {
          releaseStaleScan = resolvePromise
        })
      }
      return discoverInstalledPluginsAsync(dir, log)
    },
  })
  t.after(() => registry.close())

  // Start a scan that hangs before mutation invalidation.
  const stalePromise = registry.installedPlugins()
  await firstScanStarted
  assert.equal(calls, 1)

  // Add a second plugin and invalidate via reloadPlugin while scan #1 is still in flight.
  writeMinimalPlugin(pluginsDir, 'beta', '1.0.0')
  await registry.reloadPlugin('alpha')

  // Resolving stale scan #1 must NOT populate the cache.
  releaseStaleScan?.([
    { id: 'stale', name: 'Stale', entry: { command: 'node' }, dir: join(pluginsDir, 'stale') },
  ])
  const staleRes = await stalePromise
  assert.deepEqual(
    staleRes.map((p) => p.id),
    ['stale'],
  )

  // Next call must run fresh discovery (#2) instead of returning stale result.
  const afterReloadPlugin = await registry.installedPlugins()
  assert.equal(calls, 2)
  assert.deepEqual(
    afterReloadPlugin.map((p) => p.id),
    ['alpha', 'beta'],
  )

  // syncNow invalidates cache.
  writeMinimalPlugin(pluginsDir, 'gamma', '1.0.0')
  await registry.syncNow()
  const afterSyncNow = await registry.installedPlugins()
  assert.equal(calls, 3)
  assert.deepEqual(
    afterSyncNow.map((p) => p.id),
    ['alpha', 'beta', 'gamma'],
  )

  // reload (with config change) invalidates cache.
  rmSync(join(pluginsDir, 'gamma'), { recursive: true, force: true })
  const reloaded = await registry.reload([
    {
      id: 'disabled-mcp',
      kind: 'mcp',
      name: 'Disabled MCP',
      enabled: false,
      settings: { transport: 'stdio', command: 'echo' },
    },
  ])
  assert.equal(reloaded, true)
  const afterReload = await registry.installedPlugins()
  assert.equal(calls, 4)
  assert.deepEqual(
    afterReload.map((p) => p.id),
    ['alpha', 'beta'],
  )

  // installPlugin (link mode) and removePlugin invalidate cache.
  const extSource = tempDir('sa-registry-ext-plugin-')
  writeFileSync(join(extSource, 'index.mjs'), '// noop\n', 'utf8')
  writeFileSync(
    join(extSource, 'plugin.yaml'),
    `id: linked-demo
name: Linked Demo
version: 1.0.0
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )
  const installRes = await registry.installPlugin({
    source: extSource,
    mode: 'link',
    skipSelfCheck: true,
    runSetup: false,
  })
  assert.equal(installRes.ok, true)
  const afterInstall = await registry.installedPlugins()
  assert.equal(calls, 5)
  assert.ok(afterInstall.some((p) => p.id === 'linked-demo'))

  const removeRes = await registry.removePlugin({ id: 'linked-demo', force: true })
  assert.equal(removeRes.ok, true)
  const afterRemove = await registry.installedPlugins()
  assert.equal(calls, 6)
  assert.ok(!afterRemove.some((p) => p.id === 'linked-demo'))

  // close invalidates cache.
  await registry.close()
  await registry.installedPlugins()
  assert.equal(calls, 7)
})

test('manifest and install.json readers reject symlinks and allow link mode under symlinked parent paths', async () => {
  const root = tempDir('sa-discovery-symlinks-')
  const outsideFile = join(root, 'outside.txt')
  writeFileSync(outsideFile, 'id: leaked\nentry:\n  command: node\n', 'utf8')
  const outsideMeta = join(root, 'outside-install.json')
  writeFileSync(outsideMeta, '{"mode":"managed"}\n', 'utf8')

  // 1) Symlinked plugin.yaml
  const symYamlDir = join(root, 'sym-yaml')
  mkdirSync(symYamlDir, { recursive: true })
  symlinkSync(outsideFile, join(symYamlDir, 'plugin.yaml'))
  assert.throws(() => loadPluginManifest(symYamlDir), /symbolic link/i)
  await assert.rejects(() => loadPluginManifestAsync(symYamlDir), /symbolic link/i)

  // 2) Symlinked plugin.yml
  const symYmlDir = join(root, 'sym-yml')
  mkdirSync(symYmlDir, { recursive: true })
  symlinkSync(outsideFile, join(symYmlDir, 'plugin.yml'))
  assert.throws(() => loadPluginManifest(symYmlDir), /symbolic link/i)
  await assert.rejects(() => loadPluginManifestAsync(symYmlDir), /symbolic link/i)

  // 3) Symlinked install.json
  const symMetaDir = join(root, 'sym-meta')
  mkdirSync(symMetaDir, { recursive: true })
  symlinkSync(outsideMeta, join(symMetaDir, 'install.json'))
  assert.throws(() => readPluginInstallMetadata(symMetaDir), /symbolic link/i)
  await assert.rejects(() => readPluginInstallMetadataAsync(symMetaDir), /symbolic link/i)

  // 4) mode: 'link' where sourceDir lives under a symlinked parent path continues to work
  const realParent = join(root, 'real-parent')
  writeMinimalPlugin(realParent, 'dev-plug', '1.0.0')
  const symlinkedParent = join(root, 'symlinked-parent')
  symlinkSync(realParent, symlinkedParent)

  const linkEntryDir = join(root, 'plugins', 'dev-plug')
  mkdirSync(linkEntryDir, { recursive: true })
  writeFileSync(
    join(linkEntryDir, 'install.json'),
    JSON.stringify({ mode: 'link', sourceDir: join(symlinkedParent, 'dev-plug') }),
    'utf8',
  )

  const syncManifest = loadPluginManifest(linkEntryDir)
  assert.equal(syncManifest.id, 'dev-plug')
  assert.equal(syncManifest.installMeta?.mode, 'link')
  const asyncManifest = await loadPluginManifestAsync(linkEntryDir)
  assert.equal(asyncManifest.id, 'dev-plug')
  assert.equal(asyncManifest.installMeta?.mode, 'link')

  // 5) discoverInstalledPlugins and discoverInstalledPluginsAsync reject symlinked <hubDir>/plugins/<id> roots
  const outsidePlugins = join(root, 'outside-plugins')
  writeMinimalPlugin(outsidePlugins, 'escaped-plug', '1.0.0')
  const hubPlugins = join(root, 'hub-plugins')
  mkdirSync(hubPlugins, { recursive: true })
  writeMinimalPlugin(hubPlugins, 'real-plug', '1.0.0')
  symlinkSync(join(outsidePlugins, 'escaped-plug'), join(hubPlugins, 'escaped-plug'))

  const syncLogs: Record<string, unknown>[] = []
  const discoveredSync = discoverInstalledPlugins(hubPlugins, (e) => syncLogs.push(e))
  assert.deepEqual(
    discoveredSync.map((p) => p.id),
    ['real-plug'],
  )
  assert.ok(
    syncLogs.some(
      (e) => e.kind === 'plugin.manifest_error' && /symbolic link/i.test(String(e.error ?? '')),
    ),
  )

  const asyncLogs: Record<string, unknown>[] = []
  const discoveredAsync = await discoverInstalledPluginsAsync(hubPlugins, (e) => asyncLogs.push(e))
  assert.deepEqual(
    discoveredAsync.map((p) => p.id),
    ['real-plug'],
  )
  assert.ok(
    asyncLogs.some(
      (e) => e.kind === 'plugin.manifest_error' && /symbolic link/i.test(String(e.error ?? '')),
    ),
  )
})
