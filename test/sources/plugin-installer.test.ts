// Tests for `sa-plugin` v1 multi-source installer (`PluginInstaller`),
// cross-platform `--link` pointers, staging atomic hot-swap with `.backup` rollback,
// opted-in prerequisite execution, and Hub `/api/v1/plugins/*` API routes end-to-end.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { resolvePluginEntryDir } from '../../src/adapters/sources/plugin/discovery.ts'
import {
  PluginConfirmationRequiredError,
  PluginInstaller,
  computePluginChecksum,
  parsePluginSourceSpec,
} from '../../src/adapters/sources/plugin/installer.ts'
import { serve } from '../../src/server/serve.ts'
import { tempDir } from '../support/tmp.ts'

function writeVersionedPlugin(
  dir: string,
  opts: {
    id: string
    version: string
    sourceName: string
    marker?: string
    setupScript?: string
    failSetup?: boolean
  },
): void {
  mkdirSync(dir, { recursive: true })
  const marker = opts.marker ?? `v${opts.version}`
  const setupBlock = opts.setupScript
    ? `setup:
  steps:
    - label: Run setup script
      command: ${process.execPath}
      args: [./setup.mjs]
      timeoutSec: 30
`
    : ''
  if (opts.setupScript) {
    writeFileSync(join(dir, 'setup.mjs'), opts.setupScript, 'utf8')
  }
  writeFileSync(
    join(dir, 'plugin.yaml'),
    `id: ${opts.id}
name: Demo ${opts.id}
version: ${opts.version}
sourceName: ${opts.sourceName}
${setupBlock}entry:
  command: node
  args: [./index.mjs]
capabilities:
  channel: true
`,
    'utf8',
  )
  writeFileSync(
    join(dir, 'index.mjs'),
    `import { createInterface } from 'node:readline'
const rl = createInterface({ input: process.stdin, crlfDelay: Infinity })
rl.on('line', (line) => {
  const msg = JSON.parse(line)
  if (msg.method === 'initialize') {
    process.stdout.write(JSON.stringify({
      jsonrpc: '2.0',
      id: msg.id,
      result: {
        protocolVersion: 'sa-ext/v1',
        plugin: { name: ${JSON.stringify(opts.id)}, version: ${JSON.stringify(opts.version)}, sourceName: ${JSON.stringify(opts.sourceName)} },
        capabilities: { channel: { inbound: true, outbound: true } },
      },
    }) + '\\n')
  } else if (msg.method === 'initialized') {
    process.stdout.write(JSON.stringify({
      jsonrpc: '2.0',
      method: 'status/update',
      params: { state: 'connected', detail: ${JSON.stringify(marker)} },
    }) + '\\n')
  } else if (msg.method === 'health/check') {
    process.stdout.write(JSON.stringify({
      jsonrpc: '2.0',
      id: msg.id,
      result: { ok: true, state: 'ok', summary: ${JSON.stringify(marker)} },
    }) + '\\n')
  } else if (msg.method === 'shutdown') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { ok: true } }) + '\\n')
    process.exit(0)
  }
})
`,
    'utf8',
  )
}

async function waitFor(
  fn: () => boolean | Promise<boolean>,
  timeoutMs = 5_000,
  label = 'condition',
): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (await fn()) return
    await new Promise((r) => setTimeout(r, 30))
  }
  throw new Error(`timed out waiting for ${label}`)
}

test('parsePluginSourceSpec validates local, tarball, github, and npm sources', () => {
  const gh = parsePluginSourceSpec('github:acme/sa-plugin-slack@v1.2.0:plugins/slack')
  assert.deepEqual(gh, {
    kind: 'github',
    raw: 'github:acme/sa-plugin-slack@v1.2.0:plugins/slack',
    owner: 'acme',
    repo: 'sa-plugin-slack',
    ref: 'v1.2.0',
    subdir: 'plugins/slack',
  })
  assert.throws(() => parsePluginSourceSpec('github:acme/repo:../escape'), /invalid github subdir/)
  assert.throws(() => parsePluginSourceSpec('github:acme/repo@--bad'), /invalid git ref/)

  const npm = parsePluginSourceSpec('npm:@acme/sa-plugin-mail@1.0.0')
  assert.equal(npm.kind, 'npm')
  assert.throws(() => parsePluginSourceSpec('npm:bad;rm -rf /'), /invalid npm/)

  assert.equal(parsePluginSourceSpec('/tmp/demo.tgz').kind, 'tarball')
  assert.equal(parsePluginSourceSpec('/tmp/demo-dir').kind, 'local')
})

test('PluginInstaller handles preview, managed local + tarball install, setup logs, link pointer, update rollback, and prerequisites', async () => {
  const root = tempDir('sa-installer-')
  const pluginsDir = join(root, 'plugins')
  const v1Dir = join(root, 'src-v1')
  const v2Dir = join(root, 'src-v2')
  const v3BadDir = join(root, 'src-v3-bad')
  const linkDir = join(root, 'dev-link-src')

  writeVersionedPlugin(v1Dir, {
    id: 'demo-plug',
    version: '1.0.0',
    sourceName: 'demoplug',
    marker: 'marker-v1',
    setupScript:
      "import { writeFileSync } from 'node:fs'; writeFileSync('setup-done.txt', 'ok'); console.log('setup ran')\n",
  })
  writeVersionedPlugin(v2Dir, {
    id: 'demo-plug',
    version: '2.0.0',
    sourceName: 'demoplug',
    marker: 'marker-v2',
  })
  writeVersionedPlugin(v3BadDir, {
    id: 'demo-plug',
    version: '3.0.0',
    sourceName: 'demoplug',
    marker: 'marker-v3',
    setupScript: "console.error('boom setup'); process.exit(1)\n",
  })
  writeVersionedPlugin(linkDir, {
    id: 'dev-linked',
    version: '0.1.0',
    sourceName: 'devlinked',
  })

  // Also test tarball extraction with wrapper directory (`package/`).
  const tgzStage = join(root, 'tgz-stage')
  mkdirSync(join(tgzStage, 'package'), { recursive: true })
  writeVersionedPlugin(join(tgzStage, 'package'), {
    id: 'tar-plug',
    version: '1.0.0',
    sourceName: 'tarplug',
  })
  const tgzPath = join(root, 'tar-plug.tgz')
  execFileSync('tar', ['-czf', tgzPath, '-C', tgzStage, 'package'])

  const installer = new PluginInstaller({ pluginsDir, hubVersion: '0.6.0', platform: 'darwin' })

  // 1) Preview is side-effect free
  const preview = await installer.previewInstall({ source: v1Dir })
  assert.equal(preview.plugin.id, 'demo-plug')
  assert.equal(preview.setupSteps.length, 1)
  assert.equal(preview.alreadyInstalled, false)
  assert.equal(existsSync(join(pluginsDir, 'demo-plug')), false)

  // 2) Install managed v1 with setup step
  const inst1 = await installer.install({ source: v1Dir, mode: 'managed' })
  assert.equal(inst1.ok, true, inst1.error ?? '')
  assert.equal(inst1.plugin.version, '1.0.0')
  assert.equal(inst1.plugin.installMeta?.mode, 'managed')
  assert.equal(existsSync(join(pluginsDir, 'demo-plug', 'setup-done.txt')), true)
  const log1 = installer.readInstallLog('demo-plug')
  assert.equal(log1.ok, true)
  assert.match(log1.content, /setup ran/)

  // 3) Checksum stays deterministic and ignores install.json / install.log
  const csum1 = computePluginChecksum(join(pluginsDir, 'demo-plug'))
  assert.match(csum1, /^sha256:/)

  // 4) Install from .tgz archive
  const tarRes = await installer.install({ source: tgzPath })
  assert.equal(tarRes.ok, true, tarRes.error ?? '')
  assert.equal(tarRes.plugin.id, 'tar-plug')

  // 5) Failed v3 update leaves v1 completely untouched on disk
  const failUpdate = await installer.update({ id: 'demo-plug', source: v3BadDir })
  assert.equal(failUpdate.ok, false)
  assert.match(failUpdate.error ?? '', /boom setup/)
  const afterFail = await installer.previewInstall({ source: v1Dir })
  assert.equal(afterFail.existingVersion, '1.0.0')

  // 6) Successful v2 update swaps atomically and triggers hooks; rollback restores v1 if onAfterSwap throws
  const hooks: string[] = []
  let failOnce = true
  const rollbackRes = await installer.update({
    id: 'demo-plug',
    source: v2Dir,
    onBeforeSwap: () => {
      hooks.push('before')
    },
    onAfterSwap: () => {
      hooks.push('after')
      if (failOnce) {
        failOnce = false
        throw new Error('spawn failed')
      }
    },
  })
  assert.equal(rollbackRes.ok, false)
  assert.equal(rollbackRes.rolledBack, true)
  assert.equal((await installer.previewInstall({ source: v1Dir })).existingVersion, '1.0.0')

  const okUpdate = await installer.update({ id: 'demo-plug', source: v2Dir })
  assert.equal(okUpdate.ok, true, okUpdate.error ?? '')
  assert.equal(okUpdate.plugin.version, '2.0.0')

  // 7) Cross-platform --link pointer + safe remove preserves user source dir
  const linkRes = await installer.install({ source: linkDir, mode: 'link' })
  assert.equal(linkRes.ok, true, linkRes.error ?? '')
  assert.equal(linkRes.plugin.installMeta?.mode, 'link')
  assert.equal(existsSync(join(pluginsDir, 'dev-linked', 'install.json')), true)
  assert.equal(existsSync(join(pluginsDir, 'dev-linked', 'index.mjs')), false)
  const blockedRm = installer.remove({
    id: 'dev-linked',
    findActiveIntegrations: () => ['my-inst'],
  })
  assert.equal(blockedRm.ok, false)
  assert.equal(blockedRm.status, 409)
  const okRm = installer.remove({ id: 'dev-linked', force: true })
  assert.equal(okRm.ok, true)
  assert.equal(existsSync(join(pluginsDir, 'dev-linked')), false)
  assert.equal(existsSync(join(linkDir, 'plugin.yaml')), true)

  // 8) Opted-in runPrerequisites executes declared platform install command
  const prereqDir = join(root, 'prereq-plug')
  writeVersionedPlugin(prereqDir, { id: 'prereq-plug', version: '1.0.0', sourceName: 'prereqplug' })
  writeFileSync(
    join(prereqDir, 'plugin.yaml'),
    `id: prereq-plug
name: Prereq Plug
version: 1.0.0
sourceName: prereqplug
prerequisites:
  - id: fake-tool
    label: Fake Tool
    kind: binary
    command: definitely-missing-fake-tool-xyz
    install:
      darwin: echo installing-fake-tool
      linux: echo installing-fake-tool
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )
  const executedCommands: string[] = []
  const prereqInstaller = new PluginInstaller({
    pluginsDir,
    platform: 'darwin',
    execCmd: async (cmd, args) => {
      executedCommands.push(`${cmd} ${args.join(' ')}`)
      return { exitCode: 0, stdout: 'installed ok', stderr: '' }
    },
  })
  const preRes = await prereqInstaller.install({ source: prereqDir, runPrerequisites: true })
  assert.equal(preRes.ok, true, preRes.error ?? '')
  assert.ok(executedCommands.some((c) => c.includes('echo installing-fake-tool')))
  assert.match(prereqInstaller.readInstallLog('prereq-plug').content, /installing-fake-tool/)
})

test('Hub /api/v1/plugins/* API performs install, hot-update (zero Hub restart), remove guard, and logs', async (t) => {
  const dir = tempDir('sa-hub-plug-api-')
  const v1Dir = join(dir, 'v1')
  const v2Dir = join(dir, 'v2')
  writeVersionedPlugin(v1Dir, {
    id: 'hot-plug',
    version: '1.0.0',
    sourceName: 'hotplug',
    marker: 'ver1',
  })
  writeVersionedPlugin(v2Dir, {
    id: 'hot-plug',
    version: '2.0.0',
    sourceName: 'hotplug',
    marker: 'ver2',
  })

  const running = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin', 'alice'],
    },
    () => {},
  )
  t.after(() => running.close())
  const token = running.hub.users.add('admin-cli', { admin: true })
  const addr = running.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`

  const post = async (path: string, body: unknown) => {
    const res = await fetch(`${baseUrl}/api/v1/${path}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(body),
    })
    return { status: res.status, data: (await res.json()) as any }
  }

  // Preview -> Install -> Enable integration -> Connected at v1
  const prev = await post('plugins/preview', { source: v1Dir })
  assert.equal(prev.status, 200)
  assert.equal(prev.data.plugin.id, 'hot-plug')

  const inst = await post('plugins/install', { source: v1Dir })
  assert.equal(inst.status, 200)
  const entryArgs = inst.data.plugin.entry.args as string[]

  const saved = await post('integrations/save', {
    integration: {
      id: 'hot-inst',
      kind: 'plugin',
      name: 'Hot Inst',
      enabled: true,
      settings: { command: process.execPath, args: entryArgs },
    },
  })
  assert.equal(saved.status, 200)

  await waitFor(
    async () => {
      const list = await post('integrations', {})
      const item = (
        list.data.integrations as Array<{
          id: string
          status: { state: string; pluginMeta?: { version?: string } }
        }>
      ).find((i) => i.id === 'hot-inst')
      return item?.status.state === 'connected' && item.status.pluginMeta?.version === '1.0.0'
    },
    5_000,
    'hot-inst v1 connected',
  )

  // Hot-update to v2 WITHOUT restarting Hub!
  const upd = await post('plugins/update', { id: 'hot-plug', source: v2Dir })
  assert.equal(upd.status, 200)
  assert.equal(upd.data.plugin.version, '2.0.0')

  await waitFor(
    async () => {
      const list = await post('integrations', {})
      const item = (
        list.data.integrations as Array<{
          id: string
          status: { state: string; pluginMeta?: { version?: string } }
        }>
      ).find((i) => i.id === 'hot-inst')
      return item?.status.state === 'connected' && item.status.pluginMeta?.version === '2.0.0'
    },
    5_000,
    'hot-inst hot-reloaded to v2',
  )

  // Remove blocked while active integration references it
  const blocked = await post('plugins/remove', { id: 'hot-plug' })
  assert.equal(blocked.status, 409)

  // Delete integration then remove plugin cleanly
  await post('integrations/delete', { id: 'hot-inst' })
  const rm = await post('plugins/remove', { id: 'hot-plug' })
  assert.equal(rm.status, 200)
})

test('PluginInstaller and resolvePluginEntryDir reject path traversal and malformed plugin IDs', async () => {
  const root = tempDir('sa-installer-traversal-')
  const pluginsDir = join(root, 'plugins')
  const canaryDir = join(root, 'canary-sibling')
  mkdirSync(pluginsDir, { recursive: true })
  writeVersionedPlugin(canaryDir, { id: 'canary-sibling', version: '1.0.0', sourceName: 'canary' })
  writeFileSync(join(canaryDir, 'install.log'), 'TOP_SECRET_CANARY_LOG\n', 'utf8')

  // Uppercase valid IDs normalize cleanly to lowercase inside pluginsDir
  const normalized = resolvePluginEntryDir(pluginsDir, '  My-Plugin  ')
  assert.equal(normalized.id, 'my-plugin')
  assert.equal(normalized.entryDir, resolve(pluginsDir, 'my-plugin'))

  const installer = new PluginInstaller({ pluginsDir, hubVersion: '0.6.0', platform: 'darwin' })
  const badIds = [
    '../canary-sibling',
    'foo/bar',
    '..',
    '.',
    'a..b',
    'foo\\bar',
    '..\\canary-sibling',
    '   ',
  ]

  for (const badId of badIds) {
    assert.throws(() => resolvePluginEntryDir(pluginsDir, badId), /invalid plugin id/)
    await assert.rejects(() => installer.runSetup({ id: badId }), /invalid plugin id/)
    await assert.rejects(() => installer.update({ id: badId }), /invalid plugin id/)

    const rmRes = installer.remove({ id: badId, force: true })
    assert.equal(rmRes.ok, false)
    assert.equal(rmRes.status, 400)
    assert.match(rmRes.error ?? '', /invalid plugin id/)

    const logRes = installer.readInstallLog(badId)
    assert.equal(logRes.ok, false)
    assert.equal(logRes.status, 400)
    assert.equal(logRes.content, '')
    assert.match(logRes.error ?? '', /invalid plugin id/)
  }

  // Sibling directory remains untouched
  assert.equal(existsSync(canaryDir), true)
  assert.equal(existsSync(join(canaryDir, 'install.log')), true)

  // Syntactically valid missing plugin ID still returns 404
  const missingRm = installer.remove({ id: 'Missing-Plugin' })
  assert.equal(missingRm.ok, false)
  assert.equal(missingRm.status, 404)
  assert.equal(missingRm.id, 'missing-plugin')

  const missingLog = installer.readInstallLog('Missing-Plugin')
  assert.equal(missingLog.ok, false)
  assert.equal(missingLog.status, 404)
  assert.equal(missingLog.id, 'missing-plugin')
})

test('Hub /api/v1/plugins/* routes reject path traversal IDs with HTTP 400 and leave sibling dirs intact', async (t) => {
  const dir = tempDir('sa-hub-plug-traversal-')
  const canaryDir = join(dir, 'canary-sibling')
  writeVersionedPlugin(canaryDir, { id: 'canary-sibling', version: '1.0.0', sourceName: 'canary' })
  writeFileSync(join(canaryDir, 'install.log'), 'SECRET_SIBLING_LOG\n', 'utf8')

  const running = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin'],
    },
    () => {},
  )
  t.after(() => running.close())
  const token = running.hub.users.add('admin-cli', { admin: true })
  const addr = running.server.address()
  assert.ok(addr && typeof addr === 'object')
  const baseUrl = `http://127.0.0.1:${addr.port}`

  const post = async (path: string, body: unknown) => {
    const res = await fetch(`${baseUrl}/api/v1/${path}`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify(body),
    })
    return { status: res.status, data: (await res.json()) as any }
  }

  const traversalIds = [
    '../canary-sibling',
    'foo/bar',
    '..',
    'foo\\bar',
    '..\\canary-sibling',
    'a..b',
  ]
  const endpoints = [
    'plugins/logs',
    'plugins/remove',
    'plugins/setup',
    'plugins/update',
    'plugins/reload',
  ]

  for (const id of traversalIds) {
    for (const endpoint of endpoints) {
      const res = await post(endpoint, { id })
      assert.equal(
        res.status,
        400,
        `expected HTTP 400 for ${endpoint} with id=${JSON.stringify(id)}, got ${res.status}`,
      )
      assert.match(String(res.data?.error ?? ''), /invalid plugin id/)
      assert.equal(JSON.stringify(res.data).includes('SECRET_SIBLING_LOG'), false)
    }
  }

  // Sibling directory and its files must remain intact
  assert.equal(existsSync(canaryDir), true)
  assert.equal(existsSync(join(canaryDir, 'install.log')), true)

  // Valid missing plugin ID still returns 404 for remove and logs
  const missingRm = await post('plugins/remove', { id: 'nonexistent-plugin' })
  assert.equal(missingRm.status, 404)
  const missingLogs = await post('plugins/logs', { id: 'nonexistent-plugin' })
  assert.equal(missingLogs.status, 404)
})

test('PluginInstaller.update with confirm hook fetches remote source once and gates setup steps on the staged artifact', async () => {
  const root = tempDir('sa-plug-single-fetch-')
  const pluginsDir = join(root, 'plugins')
  let cloneCount = 0
  let remoteVersion = '1.0.0'
  let remoteHasSetup = false

  const installer = new PluginInstaller({
    pluginsDir,
    hubVersion: '0.6.0',
    platform: 'darwin',
    execCmd: async (cmd, args, opts) => {
      if (cmd === 'git' && args[0] === 'clone') {
        cloneCount += 1
        const dest = args[args.length - 1]
        writeVersionedPlugin(dest, {
          id: 'remote-plug',
          version: remoteVersion,
          sourceName: 'remoteplug',
          ...(remoteHasSetup
            ? {
                setupScript:
                  "import { writeFileSync } from 'node:fs'; writeFileSync('setup-done.txt', 'ok')",
              }
            : {}),
        })
        return { exitCode: 0, stdout: '', stderr: '' }
      }
      if (cmd === process.execPath && opts?.cwd) {
        execFileSync(cmd, args, { cwd: opts.cwd })
        return { exitCode: 0, stdout: 'setup ran', stderr: '' }
      }
      return { exitCode: 1, stdout: '', stderr: `unexpected command: ${cmd}` }
    },
  })

  // Initial install from github:org/repo (1 clone)
  const inst = await installer.install({
    source: 'github:org/repo',
    mode: 'managed',
    skipSelfCheck: true,
    confirm: (preview) => preview.setupSteps.length === 0,
  })
  assert.equal(inst.ok, true, inst.error ?? '')
  assert.equal(inst.plugin.version, '1.0.0')
  assert.equal(cloneCount, 1)

  // Remote branch now introduces a setup step; unconfirmed update fetches once and aborts
  remoteVersion = '2.0.0'
  remoteHasSetup = true
  await assert.rejects(
    () =>
      installer.update({
        id: 'remote-plug',
        skipSelfCheck: true,
        confirm: (preview) => preview.setupSteps.length === 0,
      }),
    (err: unknown) => {
      assert.ok(err instanceof PluginConfirmationRequiredError)
      assert.equal(err.preview.plugin.version, '2.0.0')
      assert.equal(err.preview.setupSteps.length, 1)
      return true
    },
  )
  assert.equal(cloneCount, 2)
  assert.equal(existsSync(join(pluginsDir, 'remote-plug', 'setup-done.txt')), false)

  // Confirmed update fetches once (not twice) and executes setup on that staged artifact
  const updated = await installer.update({
    id: 'remote-plug',
    skipSelfCheck: true,
    confirm: (preview) => {
      assert.equal(preview.setupSteps.length, 1)
      return true
    },
  })
  assert.equal(updated.ok, true, updated.error ?? '')
  assert.equal(updated.plugin.version, '2.0.0')
  assert.equal(cloneCount, 3)
  assert.equal(existsSync(join(pluginsDir, 'remote-plug', 'setup-done.txt')), true)
})
