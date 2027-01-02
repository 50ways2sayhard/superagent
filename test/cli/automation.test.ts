// Tests for `superagent integrations`, `superagent cron`, `superagent hooks`,
// remote `superagent plugin` Hub routing, flag conflicts, and 401/403 error recovery hints.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { existsSync, mkdirSync, writeFileSync } from 'node:fs'
import type { AddressInfo } from 'node:net'
import { join, resolve } from 'node:path'
import { ApiError, formatApiError } from '../../clients/cli/client.ts'
import { serve } from '../../src/server/serve.ts'
import { tempDir } from '../support/tmp.ts'

const CLI_MAIN = resolve(import.meta.dirname, '../../clients/cli/main.ts')

function runCli(
  args: string[],
  env: Record<string, string> = {},
): Promise<{ code: number; stdout: string; stderr: string }> {
  return new Promise((res) => {
    execFile(
      process.execPath,
      ['--no-warnings', CLI_MAIN, ...args],
      {
        timeout: 10_000,
        env: {
          ...process.env,
          SA_CLIENT_CONFIG: join(tempDir('sa-auto-cfg-'), 'client.json'),
          ...env,
        },
      },
      (err, stdout, stderr) => {
        const code =
          err && typeof (err as { code?: unknown }).code === 'number'
            ? (err as { code: number }).code
            : 0
        res({ code, stdout: String(stdout ?? ''), stderr: String(stderr ?? '') })
      },
    )
  })
}

async function startServedHub(t: test.TestContext) {
  const dir = tempDir('sa-auto-hub-')
  const served = await serve(
    {
      port: 0,
      publicUrl: 'http://127.0.0.1:0',
      db: join(dir, 'hub.db'),
      admin: { login: 'admin' },
      allowlist: ['admin', 'bob'],
    },
    () => {},
  )
  t.after(() => served.close())
  const adminToken = served.hub.users.add('admin-cli', { admin: true })
  const userToken = served.hub.users.add('bob', { admin: false })
  const readonlyToken = served.hub.users.add('ro-dbg', { scope: 'readonly_debug' })
  const baseUrl = `http://127.0.0.1:${(served.server.address() as AddressInfo).port}`
  return { dir, served, adminToken, userToken, readonlyToken, baseUrl }
}

test('plugin target flag conflicts exit 64 without mutating local disk', async () => {
  const localDir = tempDir('sa-plug-conflict-')
  const cases = [
    ['plugin', 'list', '--hub', 'http://127.0.0.1:8787', '--local'],
    ['plugin', 'list', '--hub', 'http://127.0.0.1:8787', '--dir', localDir],
    ['plugin', 'install', localDir, '--hub', 'http://127.0.0.1:8787', '--local', '--yes'],
    ['plugin', 'setup', 'demo', '--hub', 'http://127.0.0.1:8787', '--local', '--yes'],
    ['plugin', 'update', 'demo', '--hub', 'http://127.0.0.1:8787', '--dir', localDir, '--yes'],
    ['plugin', 'remove', 'demo', '--hub', 'http://127.0.0.1:8787', '--local'],
    ['plugin', 'logs', 'demo', '--hub', 'http://127.0.0.1:8787', '--local'],
    ['plugin', 'test', localDir, '--hub', 'http://127.0.0.1:8787'],
  ]
  const results = await Promise.all(cases.map((args) => runCli(args)))
  for (let i = 0; i < cases.length; i++) {
    assert.equal(results[i].code, 64, `expected exit 64 for ${cases[i].join(' ')}`)
    assert.match(results[i].stderr, /--hub/)
  }
  assert.equal(existsSync(join(localDir, 'plugins')), false)
})

test('remote plugin lifecycle routes through Hub API and leaves local ~/.superagent/plugins untouched', async (t) => {
  const { dir: hubDir, baseUrl, adminToken } = await startServedHub(t)
  const fakeHome = tempDir('sa-plug-home-')
  const savedCfg = join(fakeHome, '.superagent', 'client.json')
  mkdirSync(join(fakeHome, '.superagent'), { recursive: true })
  writeFileSync(savedCfg, JSON.stringify({ hub: baseUrl, token: adminToken }), 'utf8')

  const srcDir = tempDir('sa-plug-remote-src-')
  writeFileSync(join(srcDir, 'setup.mjs'), "console.log('remote-setup-ran')\n", 'utf8')
  writeFileSync(
    join(srcDir, 'index.mjs'),
    `import { createInterface } from 'node:readline'
createInterface({ input: process.stdin, crlfDelay: Infinity }).on('line', (line) => {
  const msg = JSON.parse(line)
  if (msg.method === 'initialize') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 'sa-ext/v1', plugin: { name: 'remote-demo', version: '1.0.0', sourceName: 'remotedemo' }, capabilities: { notices: true } } }) + '\\n')
  } else if (msg.method === 'health/check') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { ok: true, summary: 'healthy' } }) + '\\n')
  } else if (msg.method === 'shutdown') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { ok: true } }) + '\\n')
    process.exit(0)
  }
})
`,
    'utf8',
  )
  writeFileSync(
    join(srcDir, 'plugin.yaml'),
    `id: remote-demo
name: Remote Demo
version: 1.0.0
sourceName: remotedemo
setup:
  steps:
    - label: Print marker
      command: ${process.execPath}
      args: [./setup.mjs]
entry:
  command: node
  args: [./index.mjs]
capabilities:
  notices: true
`,
    'utf8',
  )

  const savedEnv = { HOME: fakeHome, SA_CLIENT_CONFIG: savedCfg }

  // 1. Install without --yes previews setup steps via plugins/preview and stops with exit 1
  const previewBlocked = await runCli(['plugin', 'install', srcDir, '--json'], savedEnv)
  assert.equal(previewBlocked.code, 1)
  const previewJson = JSON.parse(previewBlocked.stdout) as {
    ok: boolean
    confirmationRequired?: boolean
    hub?: string
    preview?: { setupSteps?: unknown[] }
  }
  assert.equal(previewJson.ok, false)
  assert.equal(previewJson.confirmationRequired, true)
  assert.equal(previewJson.hub, baseUrl)
  assert.equal(previewJson.preview?.setupSteps?.length, 1)
  assert.equal(existsSync(join(hubDir, 'plugins', 'remote-demo')), false)
  assert.equal(existsSync(join(fakeHome, '.superagent', 'plugins')), false)

  // 2. Install with --yes installs on remote Hub and prints target Hub URL
  const installed = await runCli(['plugin', 'install', srcDir, '--yes'], savedEnv)
  assert.equal(installed.code, 0, installed.stderr)
  assert.ok(installed.stdout.includes(baseUrl), installed.stdout)
  assert.equal(existsSync(join(hubDir, 'plugins', 'remote-demo', 'plugin.yaml')), true)
  assert.equal(existsSync(join(fakeHome, '.superagent', 'plugins')), false)

  // 3. List via SA_HUB sees remote plugin; --local sees empty local dir
  const remoteList = await runCli(['plugin', 'list', '--json'], {
    HOME: fakeHome,
    SA_HUB: baseUrl,
    SA_TOKEN: adminToken,
  })
  assert.equal(remoteList.code, 0, remoteList.stderr)
  const remoteListJson = JSON.parse(remoteList.stdout) as {
    hub: string
    plugins: Array<{ id: string }>
  }
  assert.equal(remoteListJson.hub, baseUrl)
  assert.deepEqual(
    remoteListJson.plugins.map((p) => p.id),
    ['remote-demo'],
  )

  const localList = await runCli(['plugin', 'list', '--local', '--json'], savedEnv)
  assert.equal(localList.code, 0, localList.stderr)
  assert.deepEqual(JSON.parse(localList.stdout).plugins, [])

  // 4. Remote logs, setup --yes, update --yes, remove
  const logs = await runCli(['plugin', 'logs', 'remote-demo'], savedEnv)
  assert.equal(logs.code, 0, logs.stderr)
  assert.match(logs.stdout, /remote-setup-ran/)

  const setup = await runCli(['plugin', 'setup', 'remote-demo', '--yes'], savedEnv)
  assert.equal(setup.code, 0, setup.stderr)
  assert.ok(setup.stdout.includes(baseUrl), setup.stdout)

  const updated = await runCli(['plugin', 'update', 'remote-demo', '--yes'], savedEnv)
  assert.equal(updated.code, 0, updated.stderr)
  assert.ok(updated.stdout.includes(baseUrl), updated.stdout)

  const removed = await runCli(['plugin', 'remove', 'remote-demo', '--yes'], savedEnv)
  assert.equal(removed.code, 0, removed.stderr)
  assert.ok(removed.stdout.includes(baseUrl), removed.stdout)
  assert.equal(existsSync(join(hubDir, 'plugins', 'remote-demo')), false)
  assert.equal(existsSync(join(fakeHome, '.superagent', 'plugins')), false)
})

test('superagent integrations list, save, test, sync, auth, and delete work end to end', async (t) => {
  const { dir, baseUrl, adminToken } = await startServedHub(t)
  const env = { SA_HUB: baseUrl, SA_TOKEN: adminToken }

  const scriptPath = join(dir, 'int-plugin.mjs')
  writeFileSync(
    scriptPath,
    `import { createInterface } from 'node:readline'
const send = (o) => process.stdout.write(JSON.stringify(o) + '\\n')
createInterface({ input: process.stdin, crlfDelay: Infinity }).on('line', (line) => {
  const msg = JSON.parse(line)
  if (msg.method === 'initialize') {
    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 'sa-ext/v1', plugin: { name: 'int-demo', sourceName: 'intdemo' }, capabilities: { notices: true, auth: { modes: ['device_code'] } } } })
  } else if (msg.method === 'health/check') {
    send({ jsonrpc: '2.0', id: msg.id, result: { ok: true, summary: 'integration healthy' } })
  } else if (msg.method === 'auth/begin') {
    send({ jsonrpc: '2.0', id: msg.id, result: { mode: 'device_code', sessionId: 'int-s1', verificationUrl: 'https://example.com/auth', userCode: 'INT-1234', intervalSec: 0.5 } })
  } else if (msg.method === 'auth/poll') {
    send({ jsonrpc: '2.0', id: msg.id, result: { status: 'completed', message: 'ok', credentials: { accessToken: 'int-tok', accountLabel: 'int-user' } } })
  } else if (msg.method === 'auth/logout') {
    send({ jsonrpc: '2.0', id: msg.id, result: { ok: true, message: 'cleared' } })
  } else if (msg.method === 'shutdown') {
    send({ jsonrpc: '2.0', id: msg.id, result: { ok: true } })
    process.exit(0)
  }
})
`,
    'utf8',
  )

  // Empty list
  const emptyList = await runCli(['integrations'], env)
  assert.equal(emptyList.code, 0, emptyList.stderr)
  assert.match(emptyList.stdout, /No integrations configured/)

  // Save integration
  const saved = await runCli(
    [
      'integrations',
      'save',
      'demo-int',
      '--kind',
      'plugin',
      '--name',
      'Demo Integration',
      '--settings',
      JSON.stringify({ command: process.execPath, args: [scriptPath] }),
    ],
    env,
  )
  assert.equal(saved.code, 0, saved.stderr)
  assert.match(saved.stdout, /saved integration demo-int/)
  assert.ok(saved.stdout.includes(baseUrl))

  // List human and JSON
  const listed = await runCli(['integrations', 'list'], env)
  assert.equal(listed.code, 0, listed.stderr)
  assert.match(listed.stdout, /demo-int\s+plugin/)

  const listedJson = await runCli(['integrations', 'list', '--json'], env)
  assert.equal(listedJson.code, 0, listedJson.stderr)
  assert.equal(JSON.parse(listedJson.stdout).integrations[0].id, 'demo-int')

  // Test and sync
  const tested = await runCli(['integrations', 'test', 'demo-int', '--json'], env)
  assert.equal(tested.code, 0, tested.stderr)
  assert.equal(JSON.parse(tested.stdout).ok, true)

  const synced = await runCli(['integrations', 'sync', 'demo-int', '--json'], env)
  assert.equal(synced.code, 0, synced.stderr)
  assert.equal(JSON.parse(synced.stdout).ok, true)

  // Auth begin, resume session to complete, & logout
  const authBegin = await runCli(['integrations', 'auth', 'demo-int', '--json'], env)
  assert.equal(authBegin.code, 0, authBegin.stderr)
  const beginJson = JSON.parse(authBegin.stdout) as { userCode: string; sessionId: string }
  assert.equal(beginJson.userCode, 'INT-1234')

  const authResume = await runCli(
    ['integrations', 'auth', 'demo-int', '--session', beginJson.sessionId, '--json'],
    env,
  )
  assert.equal(authResume.code, 0, authResume.stderr)
  assert.equal(JSON.parse(authResume.stdout).status, 'completed')

  const authLogout = await runCli(['integrations', 'auth', 'demo-int', '--logout', '--json'], env)
  assert.equal(authLogout.code, 0, authLogout.stderr)
  assert.equal(JSON.parse(authLogout.stdout).cleared, true)

  // Delete
  const deleted = await runCli(['integrations', 'delete', 'demo-int', '--yes'], env)
  assert.equal(deleted.code, 0, deleted.stderr)
  assert.match(deleted.stdout, /deleted integration demo-int/)
})

test('superagent cron list, save, run, and delete work end to end', async (t) => {
  const { baseUrl, adminToken } = await startServedHub(t)
  const env = { SA_HUB: baseUrl, SA_TOKEN: adminToken }

  const empty = await runCli(['cron'], env)
  assert.equal(empty.code, 0, empty.stderr)
  assert.match(empty.stdout, /No cron jobs configured/)

  const saved = await runCli(
    [
      'cron',
      'save',
      'nightly-audit',
      '--cron',
      '0 2 * * *',
      '--timezone',
      'UTC',
      '--prompt',
      'Run nightly audit',
    ],
    env,
  )
  assert.equal(saved.code, 0, saved.stderr)
  assert.match(saved.stdout, /saved cron job nightly-audit/)
  assert.ok(saved.stdout.includes(baseUrl))

  const listed = await runCli(['cron', 'list'], env)
  assert.equal(listed.code, 0, listed.stderr)
  assert.match(listed.stdout, /nightly-audit\s+enabled/)
  assert.match(listed.stdout, /0 2 \* \* \*/)

  const listedJson = await runCli(['cron', '--json'], env)
  assert.equal(listedJson.code, 0, listedJson.stderr)
  assert.equal(JSON.parse(listedJson.stdout).jobs[0].job, 'nightly-audit')

  const triggered = await runCli(['cron', 'run', 'nightly-audit', '--json'], env)
  assert.equal(triggered.code, 0, triggered.stderr)
  const trigJson = JSON.parse(triggered.stdout) as { triggerId: string; job: string }
  assert.equal(trigJson.job, 'nightly-audit')
  assert.ok(trigJson.triggerId)

  const deleted = await runCli(['cron', 'delete', 'nightly-audit', '--yes'], env)
  assert.equal(deleted.code, 0, deleted.stderr)
  assert.match(deleted.stdout, /deleted cron job nightly-audit/)
})

test('superagent hooks list, save, runs, logs, retry, and delete work end to end', async (t) => {
  const { baseUrl, adminToken } = await startServedHub(t)
  const env = { SA_HUB: baseUrl, SA_TOKEN: adminToken }

  const empty = await runCli(['hooks'], env)
  assert.equal(empty.code, 0, empty.stderr)
  assert.match(empty.stdout, /No hooks configured/)

  const saved = await runCli(
    [
      'hooks',
      'save',
      'on-plan-done',
      '--scope',
      'global',
      '--on',
      'plan.completed',
      '--command',
      'echo hook-ok',
      '--visibility',
      'summary',
    ],
    env,
  )
  assert.equal(saved.code, 0, saved.stderr)
  assert.match(saved.stdout, /saved hook on-plan-done/)
  assert.ok(saved.stdout.includes(baseUrl))

  const listed = await runCli(['hooks', 'list'], env)
  assert.equal(listed.code, 0, listed.stderr)
  assert.match(listed.stdout, /on-plan-done\s+enabled\s+global/)

  const listedJson = await runCli(['hooks', '--json'], env)
  assert.equal(listedJson.code, 0, listedJson.stderr)
  assert.equal(JSON.parse(listedJson.stdout).hooks[0].id, 'on-plan-done')

  const runs = await runCli(['hooks', 'runs', '--limit', '10', '--json'], env)
  assert.equal(runs.code, 0, runs.stderr)
  assert.deepEqual(JSON.parse(runs.stdout).runs, [])

  const missingLog = await runCli(['hooks', 'logs', 'HR-missing'], env)
  assert.equal(missingLog.code, 1)

  const missingRetry = await runCli(['hooks', 'retry', 'HR-missing'], env)
  assert.equal(missingRetry.code, 1)

  const deleted = await runCli(['hooks', 'delete', 'on-plan-done', '--yes'], env)
  assert.equal(deleted.code, 0, deleted.stderr)
  assert.match(deleted.stdout, /deleted hook on-plan-done/)
})

test('401 and 403 errors from plugin, integrations, cron, and hooks print resource-specific recovery guidance', async (t) => {
  const { baseUrl, userToken, readonlyToken } = await startServedHub(t)

  // Unit-check formatApiError resource labels for 401 and 403 across all new resource groups
  const samples: Array<[string, string]> = [
    ['plugins/install', 'plugins'],
    ['plugins/logs', 'plugins'],
    ['integrations/save', 'integrations'],
    ['cron/save', 'cron jobs'],
    ['hooks/save', 'hooks'],
  ]
  for (const [path, expectedResource] of samples) {
    const err401 = formatApiError(
      new ApiError(401, 'invalid token', {
        hub: baseUrl,
        path,
        tokenSource: { kind: 'env', name: 'SA_TOKEN' },
      }),
    )
    assert.ok(err401.includes(expectedResource), `401 for ${path}: ${err401}`)
    assert.match(err401, /superagent login --hub/)

    const err403 = formatApiError(
      new ApiError(403, 'admin only', {
        hub: baseUrl,
        path,
        tokenSource: { kind: 'env', name: 'SA_TOKEN' },
      }),
    )
    assert.ok(err403.includes(expectedResource), `403 for ${path}: ${err403}`)
    assert.match(err403, /admin privileges required/i)
  }

  // Live Hub 401 & 403 checks across plugin, integrations, cron, and hooks
  const badAuthEnv = { SA_HUB: baseUrl, SA_TOKEN: 'invalid-token' }
  const nonAdminEnv = { SA_HUB: baseUrl, SA_TOKEN: userToken }
  const roEnv = { SA_HUB: baseUrl, SA_TOKEN: readonlyToken }

  const [plug401, int403, cron403, hooksRo] = await Promise.all([
    runCli(['plugin', 'logs', 'demo'], badAuthEnv),
    runCli(['integrations', 'delete', 'demo', '--yes'], nonAdminEnv),
    runCli(['cron', 'delete', 'demo', '--yes'], nonAdminEnv),
    runCli(['hooks', 'delete', 'demo', '--yes'], roEnv),
  ])

  assert.equal(plug401.code, 1)
  assert.match(plug401.stderr, /authentication failed while accessing plugins/i)
  assert.match(plug401.stderr, /superagent login --hub/)

  assert.equal(int403.code, 1)
  assert.match(int403.stderr, /admin privileges required to modify integrations/i)

  assert.equal(cron403.code, 1)
  assert.match(cron403.stderr, /admin privileges required to modify cron jobs/i)

  assert.equal(hooksRo.code, 1)
  assert.match(hooksRo.stderr, /read-only debug token cannot modify hooks/i)
})
