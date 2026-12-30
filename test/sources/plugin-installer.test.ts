// Tests for `sa-plugin` v1 multi-source installer (`PluginInstaller`),
// cross-platform `--link` pointers, staging atomic hot-swap with `.backup` rollback,
// opted-in prerequisite execution, and Hub `/api/v1/plugins/*` API routes end-to-end.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { delimiter, join, resolve } from 'node:path'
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
  const log1 = await installer.readInstallLog('demo-plug')
  assert.equal(log1.ok, true)
  assert.match(log1.content, /setup ran/)

  // 3) Checksum stays deterministic and ignores install.json / install.log
  const csum1 = await computePluginChecksum(join(pluginsDir, 'demo-plug'))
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
  const blockedRm = await installer.remove({
    id: 'dev-linked',
    findActiveIntegrations: () => ['my-inst'],
  })
  assert.equal(blockedRm.ok, false)
  assert.equal(blockedRm.status, 409)
  const okRm = await installer.remove({ id: 'dev-linked', force: true })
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
  assert.match(
    (await prereqInstaller.readInstallLog('prereq-plug')).content,
    /installing-fake-tool/,
  )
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

    const rmRes = await installer.remove({ id: badId, force: true })
    assert.equal(rmRes.ok, false)
    assert.equal(rmRes.status, 400)
    assert.match(rmRes.error ?? '', /invalid plugin id/)

    const logRes = await installer.readInstallLog(badId)
    assert.equal(logRes.ok, false)
    assert.equal(logRes.status, 400)
    assert.equal(logRes.content, '')
    assert.match(logRes.error ?? '', /invalid plugin id/)
  }

  // Sibling directory remains untouched
  assert.equal(existsSync(canaryDir), true)
  assert.equal(existsSync(join(canaryDir, 'install.log')), true)

  // Syntactically valid missing plugin ID still returns 404
  const missingRm = await installer.remove({ id: 'Missing-Plugin' })
  assert.equal(missingRm.ok, false)
  assert.equal(missingRm.status, 404)
  assert.equal(missingRm.id, 'missing-plugin')

  const missingLog = await installer.readInstallLog('Missing-Plugin')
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

test('PluginInstaller.runSetup installs prerequisites, re-probes, runs setup steps, and handles optional/required/setup failures', async () => {
  const root = tempDir('sa-run-setup-')
  const pluginsDir = join(root, 'plugins')
  const fakeBinDir = join(root, 'bin')
  mkdirSync(fakeBinDir, { recursive: true })

  // 1) Prerequisite installation + re-probe + setup execution + onReload
  const prereqSrc = join(root, 'prereq-src')
  writeVersionedPlugin(prereqSrc, {
    id: 'setup-prereq',
    version: '1.0.0',
    sourceName: 'setupprereq',
    setupScript:
      "import { writeFileSync } from 'node:fs'; writeFileSync('setup-ran.txt', 'ok'); console.log('setup-step-ok')\n",
  })
  writeFileSync(
    join(prereqSrc, 'plugin.yaml'),
    `id: setup-prereq
name: Setup Prereq
version: 1.0.0
sourceName: setupprereq
prerequisites:
  - id: fake-cli
    label: Fake CLI
    kind: binary
    command: fake-cli-tool-sa-test
    install:
      darwin: echo install-fake-cli
      linux: echo install-fake-cli
      default: echo install-fake-cli
setup:
  steps:
    - label: Run setup script
      command: ${process.execPath}
      args: [./setup.mjs]
      timeoutSec: 30
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )

  const envWithFakeBin: NodeJS.ProcessEnv = {
    ...process.env,
    PATH: `${fakeBinDir}${delimiter}${process.env.PATH ?? ''}`,
  }
  const prereqInstaller = new PluginInstaller({
    pluginsDir,
    platform: 'linux',
    env: envWithFakeBin,
    probeExec: async () => ({ stdout: '1.2.3\n', stderr: '' }),
    execCmd: async (cmd, args, opts) => {
      if (args.some((a) => a.includes('echo install-fake-cli'))) {
        const fakeBinPath = join(fakeBinDir, 'fake-cli-tool-sa-test')
        writeFileSync(fakeBinPath, '#!/bin/sh\necho 1.2.3\n', 'utf8')
        chmodSync(fakeBinPath, 0o755)
        return { exitCode: 0, stdout: 'installed fake-cli', stderr: '' }
      }
      if (cmd === process.execPath && opts?.cwd) {
        const out = execFileSync(cmd, args, { cwd: opts.cwd, encoding: 'utf8' })
        return { exitCode: 0, stdout: out, stderr: '' }
      }
      return { exitCode: 1, stdout: '', stderr: `unexpected command: ${cmd}` }
    },
  })

  const installed = await prereqInstaller.install({
    source: prereqSrc,
    runPrerequisites: false,
    runSetup: false,
    skipSelfCheck: true,
  })
  assert.equal(installed.ok, true, installed.error ?? '')
  assert.equal(installed.prerequisites[0]?.status, 'missing')
  assert.equal(existsSync(join(pluginsDir, 'setup-prereq', 'setup-ran.txt')), false)

  const setupRes = await prereqInstaller.runSetup({
    id: 'setup-prereq',
    runPrerequisites: true,
    skipSelfCheck: true,
    onReload: async () => 2,
  })
  assert.equal(setupRes.ok, true, setupRes.error ?? '')
  assert.equal(setupRes.reloadedCount, 2)
  assert.equal(setupRes.prerequisites[0]?.status, 'ok')
  assert.equal(setupRes.plugin.prerequisiteStatus?.[0]?.status, 'ok')
  assert.equal(existsSync(join(pluginsDir, 'setup-prereq', 'setup-ran.txt')), true)
  assert.equal(setupRes.installLogPath, join(pluginsDir, 'setup-prereq', 'install.log'))
  const prereqLog = (await prereqInstaller.readInstallLog('setup-prereq')).content
  assert.match(prereqLog, /installed fake-cli/)
  assert.match(prereqLog, /setup-step-ok/)

  // 2) Optional prerequisite failure does not block setup steps
  const optSrc = join(root, 'opt-src')
  writeVersionedPlugin(optSrc, {
    id: 'opt-prereq',
    version: '1.0.0',
    sourceName: 'optprereq',
    setupScript:
      "import { writeFileSync } from 'node:fs'; writeFileSync('opt-setup-ran.txt', 'ok'); console.log('opt-setup-ok')\n",
  })
  writeFileSync(
    join(optSrc, 'plugin.yaml'),
    `id: opt-prereq
name: Optional Prereq
version: 1.0.0
sourceName: optprereq
prerequisites:
  - id: opt-tool
    label: Optional Tool
    kind: binary
    command: definitely-missing-optional-tool-xyz
    optional: true
    install:
      linux: echo install-optional-tool
      default: echo install-optional-tool
setup:
  steps:
    - label: Run optional setup
      command: ${process.execPath}
      args: [./setup.mjs]
      timeoutSec: 30
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )

  const optInstaller = new PluginInstaller({
    pluginsDir,
    platform: 'linux',
    execCmd: async (cmd, args, opts) => {
      if (args.some((a) => a.includes('echo install-optional-tool'))) {
        return { exitCode: 1, stdout: '', stderr: 'optional tool failed' }
      }
      if (cmd === process.execPath && opts?.cwd) {
        const out = execFileSync(cmd, args, { cwd: opts.cwd, encoding: 'utf8' })
        return { exitCode: 0, stdout: out, stderr: '' }
      }
      return { exitCode: 1, stdout: '', stderr: `unexpected command: ${cmd}` }
    },
  })
  const optInstalled = await optInstaller.install({
    source: optSrc,
    runPrerequisites: false,
    runSetup: false,
    skipSelfCheck: true,
  })
  assert.equal(optInstalled.ok, true, optInstalled.error ?? '')

  const optSetupRes = await optInstaller.runSetup({
    id: 'opt-prereq',
    runPrerequisites: true,
    skipSelfCheck: true,
  })
  assert.equal(optSetupRes.ok, true, optSetupRes.error ?? '')
  assert.equal(optSetupRes.logs.length, 2)
  assert.equal(optSetupRes.logs[0]?.ok, false)
  assert.equal(optSetupRes.logs[1]?.ok, true)
  assert.equal(existsSync(join(pluginsDir, 'opt-prereq', 'opt-setup-ran.txt')), true)

  // 3) Required prerequisite failure aborts before setup steps and appends to entryDir/install.log
  const reqFailSrc = join(root, 'req-fail-src')
  writeVersionedPlugin(reqFailSrc, {
    id: 'req-fail-plug',
    version: '1.0.0',
    sourceName: 'reqfailplug',
    setupScript:
      "import { writeFileSync } from 'node:fs'; writeFileSync('should-not-exist.txt', 'nope')\n",
  })
  writeFileSync(
    join(reqFailSrc, 'plugin.yaml'),
    `id: req-fail-plug
name: Required Fail Plug
version: 1.0.0
sourceName: reqfailplug
prerequisites:
  - id: req-tool
    label: Required Tool
    kind: binary
    command: definitely-missing-required-tool-xyz
    install:
      linux: echo install-required-tool
      default: echo install-required-tool
setup:
  steps:
    - label: Should not run
      command: ${process.execPath}
      args: [./setup.mjs]
      timeoutSec: 30
entry:
  command: node
  args: [./index.mjs]
`,
    'utf8',
  )

  const reqFailInstaller = new PluginInstaller({
    pluginsDir,
    platform: 'linux',
    execCmd: async (_cmd, args) => {
      if (args.some((a) => a.includes('echo install-required-tool'))) {
        return { exitCode: 1, stdout: '', stderr: 'required prereq boom' }
      }
      return { exitCode: 1, stdout: '', stderr: 'setup should not have been called' }
    },
  })
  const reqInstalled = await reqFailInstaller.install({
    source: reqFailSrc,
    runPrerequisites: false,
    runSetup: false,
    skipSelfCheck: true,
  })
  assert.equal(reqInstalled.ok, true, reqInstalled.error ?? '')

  const reqFailRes = await reqFailInstaller.runSetup({
    id: 'req-fail-plug',
    runPrerequisites: true,
    skipSelfCheck: true,
  })
  assert.equal(reqFailRes.ok, false)
  assert.match(reqFailRes.error ?? '', /required prereq boom/)
  assert.equal(reqFailRes.installedDir, join(pluginsDir, 'req-fail-plug'))
  assert.equal(reqFailRes.installLogPath, join(pluginsDir, 'req-fail-plug', 'install.log'))
  assert.equal(existsSync(join(pluginsDir, 'req-fail-plug', 'should-not-exist.txt')), false)
  assert.match(
    (await reqFailInstaller.readInstallLog('req-fail-plug')).content,
    /required prereq boom/,
  )

  // 4) Setup step failure writes failure log to entryDir/install.log and returns error
  const setupFailSrc = join(root, 'setup-fail-src')
  writeVersionedPlugin(setupFailSrc, {
    id: 'setup-fail-plug',
    version: '1.0.0',
    sourceName: 'setupfailplug',
    setupScript: "console.error('setup step boom'); process.exit(1)\n",
  })
  const setupFailInstaller = new PluginInstaller({ pluginsDir, platform: 'linux' })
  const setupFailInstalled = await setupFailInstaller.install({
    source: setupFailSrc,
    runSetup: false,
    skipSelfCheck: true,
  })
  assert.equal(setupFailInstalled.ok, true, setupFailInstalled.error ?? '')

  const setupFailRes = await setupFailInstaller.runSetup({
    id: 'setup-fail-plug',
    skipSelfCheck: true,
  })
  assert.equal(setupFailRes.ok, false)
  assert.match(setupFailRes.error ?? '', /setup step boom/)
  assert.equal(setupFailRes.installedDir, join(pluginsDir, 'setup-fail-plug'))
  assert.equal(setupFailRes.installLogPath, join(pluginsDir, 'setup-fail-plug', 'install.log'))
  assert.match(
    (await setupFailInstaller.readInstallLog('setup-fail-plug')).content,
    /setup step boom/,
  )
})

test('PluginInstaller.runSetup runs setup in linked source dir while writing logs to entryDir', async () => {
  const root = tempDir('sa-run-setup-link-')
  const pluginsDir = join(root, 'plugins')
  const linkSrcDir = join(root, 'linked-plugin-src')

  writeVersionedPlugin(linkSrcDir, {
    id: 'linked-setup-plug',
    version: '1.0.0',
    sourceName: 'linkedsetupplug',
    setupScript:
      "import { writeFileSync } from 'node:fs'; writeFileSync('linked-setup-marker.txt', process.cwd()); console.log('linked-setup-ok')\n",
  })

  const installer = new PluginInstaller({ pluginsDir, platform: 'linux' })
  const linkInstall = await installer.install({
    source: linkSrcDir,
    mode: 'link',
    runSetup: false,
    skipSelfCheck: true,
  })
  assert.equal(linkInstall.ok, true, linkInstall.error ?? '')

  const entryDir = join(pluginsDir, 'linked-setup-plug')
  const okRes = await installer.runSetup({
    id: 'linked-setup-plug',
    skipSelfCheck: true,
  })
  assert.equal(okRes.ok, true, okRes.error ?? '')
  assert.equal(okRes.mode, 'link')
  assert.equal(okRes.installedDir, entryDir)
  assert.equal(okRes.installLogPath, join(entryDir, 'install.log'))
  assert.equal(existsSync(join(linkSrcDir, 'linked-setup-marker.txt')), true)
  assert.equal(existsSync(join(entryDir, 'linked-setup-marker.txt')), false)
  assert.equal(existsSync(join(linkSrcDir, 'install.log')), false)
  assert.match(readFileSync(join(entryDir, 'install.log'), 'utf8'), /linked-setup-ok/)

  // Failing setup in link mode still writes failure log to entryDir/install.log, not linkSrcDir
  writeFileSync(
    join(linkSrcDir, 'setup.mjs'),
    "console.error('linked setup failed'); process.exit(1)\n",
    'utf8',
  )
  const failRes = await installer.runSetup({
    id: 'linked-setup-plug',
    skipSelfCheck: true,
  })
  assert.equal(failRes.ok, false)
  assert.equal(failRes.mode, 'link')
  assert.equal(failRes.installedDir, entryDir)
  assert.equal(failRes.installLogPath, join(entryDir, 'install.log'))
  assert.match(failRes.error ?? '', /linked setup failed/)
  assert.equal(existsSync(join(linkSrcDir, 'install.log')), false)
  assert.match(readFileSync(join(entryDir, 'install.log'), 'utf8'), /linked setup failed/)
})

test('computePluginChecksum matches legacy synchronous SHA-256 framing byte-for-byte', async () => {
  const root = tempDir('sa-checksum-parity-')
  mkdirSync(join(root, 'b-dir', 'nested'), { recursive: true })
  mkdirSync(join(root, 'a-dir'), { recursive: true })
  mkdirSync(join(root, '.git'), { recursive: true })
  mkdirSync(join(root, 'node_modules', 'pkg'), { recursive: true })

  // Files across nested directories, empty file, and multi-chunk binary/text file (> 64 KiB)
  writeFileSync(join(root, 'plugin.yaml'), 'id: parity-test\nname: Parity\n', 'utf8')
  writeFileSync(join(root, 'a-dir', 'empty.txt'), '')
  writeFileSync(join(root, 'a-dir', 'z.txt'), 'alpha-z\n', 'utf8')
  writeFileSync(join(root, 'b-dir', 'nested', 'large.bin'), Buffer.alloc(192 * 1024, 0x5a))

  // Skipped entries must not affect the digest
  writeFileSync(join(root, 'install.json'), '{"mode":"managed"}\n', 'utf8')
  writeFileSync(join(root, 'install.log'), 'ignored log\n', 'utf8')
  writeFileSync(join(root, '.git', 'HEAD'), 'ref: refs/heads/main\n', 'utf8')
  writeFileSync(join(root, 'node_modules', 'pkg', 'index.js'), 'module.exports = 1\n', 'utf8')

  // Reference synchronous algorithm matching the original implementation
  const skip = new Set(['install.json', 'install.log', '.git', 'node_modules'])
  const refHash = createHash('sha256')
  const walkSync = (cur: string, relBase: string) => {
    const entries = readdirSync(cur).sort((a, b) => a.localeCompare(b))
    for (const name of entries) {
      if (skip.has(name)) continue
      const full = join(cur, name)
      const rel = relBase ? `${relBase}/${name}` : name
      const st = statSync(full)
      if (st.isDirectory()) {
        refHash.update(`D:${rel}\0`)
        walkSync(full, rel)
      } else if (st.isFile()) {
        refHash.update(`F:${rel}\0`)
        refHash.update(readFileSync(full))
        refHash.update('\0')
      }
    }
  }
  walkSync(root, '')
  const expected = `sha256:${refHash.digest('hex')}`

  const actual = await computePluginChecksum(root)
  assert.equal(actual, expected)

  // Mutating skipped files must keep checksum unchanged
  writeFileSync(join(root, 'install.log'), 'changed ignored log\n', 'utf8')
  assert.equal(await computePluginChecksum(root), expected)
})

test('PluginInstaller.readInstallLog returns exact trailing bytes and truncated flag across file sizes', async () => {
  const root = tempDir('sa-log-tail-')
  const pluginsDir = join(root, 'plugins')
  const entryDir = join(pluginsDir, 'tail-plug')
  mkdirSync(entryDir, { recursive: true })
  const logPath = join(entryDir, 'install.log')

  const installer = new PluginInstaller({ pluginsDir, platform: 'linux' })

  // 1) Empty file
  writeFileSync(logPath, '', 'utf8')
  const emptyRes = await installer.readInstallLog('tail-plug', { tailBytes: 1024 })
  assert.equal(emptyRes.ok, true)
  assert.equal(emptyRes.truncated, false)
  assert.equal(emptyRes.content, '')
  assert.equal(emptyRes.logPath, logPath)

  // 2) File smaller than tailBytes
  const smallText = 'line-1\nline-2\nsmall-log\n'
  writeFileSync(logPath, smallText, 'utf8')
  const smallRes = await installer.readInstallLog('tail-plug', { tailBytes: 1024 })
  assert.equal(smallRes.ok, true)
  assert.equal(smallRes.truncated, false)
  assert.equal(smallRes.content, smallText)

  // 3) File exact length equal to tailBytes (not truncated)
  const exactText = 'E'.repeat(1024)
  writeFileSync(logPath, exactText, 'utf8')
  const exactRes = await installer.readInstallLog('tail-plug', { tailBytes: 1024 })
  assert.equal(exactRes.ok, true)
  assert.equal(exactRes.truncated, false)
  assert.equal(exactRes.content, exactText)

  // 4) File larger than tailBytes returns exact trailing bytes with truncated: true
  const prefix = 'A'.repeat(300 * 1024)
  const tail = `TAIL-START-${'Z'.repeat(1000)}-TAIL-END\n`
  const full = prefix + tail
  writeFileSync(logPath, full, 'utf8')

  const customTail = await installer.readInstallLog('tail-plug', { tailBytes: 512 })
  assert.equal(customTail.ok, true)
  assert.equal(customTail.truncated, true)
  assert.equal(Buffer.byteLength(customTail.content, 'utf8'), 512)
  assert.equal(customTail.content, full.slice(-512))

  // Default tailBytes (16 KiB)
  const defaultTail = await installer.readInstallLog('tail-plug')
  assert.equal(defaultTail.ok, true)
  assert.equal(defaultTail.truncated, true)
  assert.equal(Buffer.byteLength(defaultTail.content, 'utf8'), 16 * 1024)
  assert.equal(defaultTail.content, full.slice(-(16 * 1024)))
})

test('previewInstall, POST /api/v1/plugins/preview, and unconfirmed install never spawn prerequisite commands', async (t) => {
  const root = tempDir('sa-plug-no-spawn-preview-')
  const pluginsDir = join(root, 'plugins')
  const fakeBinDir = join(root, 'bin')
  mkdirSync(fakeBinDir, { recursive: true })

  const demoToolPath = join(fakeBinDir, 'demo-ver-cli')
  writeFileSync(demoToolPath, '#!/bin/sh\necho "demo-ver-cli 1.5.0"\n', 'utf8')
  chmodSync(demoToolPath, 0o755)

  const previewCanary = join(root, 'canary-preview.txt')
  const confirmCanary = join(root, 'canary-confirm.txt')
  const confirmedCanary = join(root, 'canary-confirmed.txt')

  const writeCanaryPlugin = (dir: string, id: string, canaryPath: string) => {
    writeVersionedPlugin(dir, { id, version: '1.0.0', sourceName: id.replace(/-/g, '') })
    writeFileSync(
      join(dir, 'plugin.yaml'),
      `id: ${id}
name: Canary ${id}
version: 1.0.0
sourceName: ${id.replace(/-/g, '')}
prerequisites:
  - id: probe
    label: Inert Canary Probe
    kind: binary
    command: touch
    checkArgs:
      - ${JSON.stringify(canaryPath)}
  - id: demo-ver
    label: Demo Version CLI
    kind: binary
    command: demo-ver-cli
    checkArgs:
      - --version
    minVersion: 1.2.0
    install:
      darwin: brew install demo-ver-cli
      linux: apt install demo-ver-cli
entry:
  command: node
  args: [./index.mjs]
`,
      'utf8',
    )
  }

  const previewPluginDir = join(root, 'preview-plugin')
  const confirmPluginDir = join(root, 'confirm-plugin')
  const confirmedPluginDir = join(root, 'confirmed-plugin')
  writeCanaryPlugin(previewPluginDir, 'preview-canary', previewCanary)
  writeCanaryPlugin(confirmPluginDir, 'confirm-canary', confirmCanary)
  writeCanaryPlugin(confirmedPluginDir, 'confirmed-canary', confirmedCanary)

  const envWithFakeBin: NodeJS.ProcessEnv = {
    ...process.env,
    PATH: `${fakeBinDir}${delimiter}${process.env.PATH ?? '/usr/bin:/bin'}`,
  }

  let probeExecCalls = 0
  const spyInstaller = new PluginInstaller({
    pluginsDir,
    platform: 'linux',
    env: envWithFakeBin,
    probeExec: async (binary, args) => {
      probeExecCalls += 1
      return { stdout: `${binary} ${args.join(' ')} 1.5.0\n`, stderr: '' }
    },
  })

  // 1) PluginInstaller.previewInstall uses PATH-only checks without spawning
  const preview = await spyInstaller.previewInstall({ source: previewPluginDir })
  assert.equal(probeExecCalls, 0)
  assert.equal(existsSync(previewCanary), false)
  const demoPreviewStatus = preview.prerequisites.find((p) => p.id === 'demo-ver')
  assert.equal(demoPreviewStatus?.status, 'ok')
  assert.equal(demoPreviewStatus?.detectedVersion, undefined)
  assert.equal(demoPreviewStatus?.minVersion, '1.2.0')
  assert.equal(demoPreviewStatus?.installCommand, 'apt install demo-ver-cli')

  // 2) PluginInstaller.install with confirm: () => false never spawns before rejecting
  await assert.rejects(
    () => spyInstaller.install({ source: confirmPluginDir, confirm: () => false }),
    (err: unknown) => {
      assert.ok(err instanceof PluginConfirmationRequiredError)
      assert.equal(err.preview.plugin.id, 'confirm-canary')
      return true
    },
  )
  assert.equal(probeExecCalls, 0)
  assert.equal(existsSync(confirmCanary), false)

  // 3) POST /api/v1/plugins/preview returns HTTP 200 and never spawns or creates canary
  const running = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(root, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin'],
    },
    () => {},
  )
  t.after(() => running.close())
  const token = running.hub.users.add('admin-cli', { admin: true })
  const addr = running.server.address()
  assert.ok(addr && typeof addr === 'object')

  const res = await fetch(`http://127.0.0.1:${addr.port}/api/v1/plugins/preview`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({ source: previewPluginDir }),
  })
  assert.equal(res.status, 200)
  const body = (await res.json()) as { plugin?: { id?: string } }
  assert.equal(body.plugin?.id, 'preview-canary')
  assert.equal(existsSync(previewCanary), false)

  // 4) Post-confirmation install and runSetup probe valid version flags and reject disallowed checkArgs
  const realExecInstaller = new PluginInstaller({
    pluginsDir,
    platform: 'linux',
    env: envWithFakeBin,
  })
  const installed = await realExecInstaller.install({
    source: confirmedPluginDir,
    confirm: (p) => {
      // Preview passed to confirm must still be non-spawning (no detectedVersion yet)
      assert.equal(existsSync(confirmedCanary), false)
      assert.equal(p.prerequisites.find((x) => x.id === 'demo-ver')?.detectedVersion, undefined)
      return true
    },
    skipSelfCheck: true,
  })
  assert.equal(installed.ok, true, installed.error ?? '')
  assert.equal(existsSync(confirmedCanary), false)
  const installedDemo = installed.prerequisites.find((p) => p.id === 'demo-ver')
  assert.equal(installedDemo?.status, 'ok')
  assert.equal(installedDemo?.detectedVersion, '1.5.0')
  const installedCanary = installed.prerequisites.find((p) => p.id === 'probe')
  assert.equal(installedCanary?.status, 'error')
  assert.match(installedCanary?.detail ?? '', /disallowed checkArgs/)

  const setupRes = await realExecInstaller.runSetup({
    id: 'confirmed-canary',
    skipSelfCheck: true,
  })
  assert.equal(setupRes.ok, true, setupRes.error ?? '')
  assert.equal(existsSync(confirmedCanary), false)
  assert.equal(setupRes.prerequisites.find((p) => p.id === 'demo-ver')?.detectedVersion, '1.5.0')
  assert.equal(setupRes.prerequisites.find((p) => p.id === 'probe')?.status, 'error')
})
