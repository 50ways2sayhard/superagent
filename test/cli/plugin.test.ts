// Tests for `superagent plugin <list|install|setup|update|remove|reload|logs|test|auth>` CLI commands.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import type { AddressInfo } from 'node:net'
import { join, resolve } from 'node:path'
import { parse as parseCliOpts } from '../../clients/cli/options.ts'
import { UsageError } from '../../clients/cli/client.ts'
import { plugin as runPluginCmd } from '../../clients/cli/commands/plugin.ts'
import { PLUGIN_DRIVER_DESCRIPTOR } from '../../src/adapters/sources/plugin/driver.ts'
import { serve } from '../../src/server/serve.ts'
import { tempDir } from '../support/tmp.ts'

const CLI_MAIN = resolve(import.meta.dirname, '../../clients/cli/main.ts')
const LARK_PLUGIN_DIR = resolve(import.meta.dirname, '../../plugins/lark-cli')
const WEBHOOK_PLUGIN_DIR = resolve(import.meta.dirname, '../../plugins/webhook')

function runCli(args: string[]): Promise<{ code: number; stdout: string; stderr: string }> {
  return new Promise((res) => {
    execFile(
      process.execPath,
      ['--no-warnings', CLI_MAIN, ...args],
      { timeout: 10_000 },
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

test(
  'superagent plugin install, list, and test work end-to-end in an isolated hub dir',
  { timeout: 30_000 },
  async () => {
    const hubDir = tempDir('sa-cli-plugin-hub-')
    const srcDir = tempDir('sa-cli-plugin-src-')

    writeFileSync(
      join(srcDir, 'plugin.yaml'),
      `id: demo-cli-plugin
name: Demo CLI Plugin
version: 0.2.0
sourceName: democli
entry:
  command: node
  args:
    - ./index.mjs
capabilities:
  notices: true
`,
      'utf8',
    )
    writeFileSync(
      join(srcDir, 'index.mjs'),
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
        plugin: { name: 'demo-cli-plugin', version: '0.2.0', sourceName: 'democli' },
        capabilities: { notices: true },
      },
    }) + '\\n')
  } else if (msg.method === 'health/check') {
    process.stdout.write(JSON.stringify({
      jsonrpc: '2.0',
      id: msg.id,
      result: { ok: true, summary: 'demo plugin healthy' },
    }) + '\\n')
  } else if (msg.method === 'shutdown') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { ok: true } }) + '\\n')
    process.exit(0)
  }
})
`,
      'utf8',
    )

    // List starts empty
    const emptyList = await runCli(['plugin', 'list', '--dir', hubDir, '--json'])
    assert.equal(emptyList.code, 0, emptyList.stderr)
    assert.deepEqual(JSON.parse(emptyList.stdout).plugins, [])

    // Install copies manifest and script into <hubDir>/plugins/<id>
    const installRes = await runCli(['plugin', 'install', srcDir, '--dir', hubDir, '--json'])
    assert.equal(installRes.code, 0, installRes.stderr)
    const installJson = JSON.parse(installRes.stdout) as { ok: boolean; installedDir: string }
    assert.equal(installJson.ok, true)
    assert.ok(existsSync(join(hubDir, 'plugins', 'demo-cli-plugin', 'plugin.yaml')))

    // Re-install without --force refuses overwrite (text and --json both exit 1)
    const dupRes = await runCli(['plugin', 'install', srcDir, '--dir', hubDir])
    assert.equal(dupRes.code, 1)
    assert.match(dupRes.stderr, /--force/)

    const dupJsonRes = await runCli(['plugin', 'install', srcDir, '--dir', hubDir, '--json'])
    assert.equal(dupJsonRes.code, 1)
    const dupJson = JSON.parse(dupJsonRes.stdout) as { ok: boolean; error?: string }
    assert.equal(dupJson.ok, false)
    assert.match(dupJson.error ?? '', /--force/)

    // Re-install with --force succeeds
    const forceRes = await runCli(['plugin', 'install', srcDir, '--dir', hubDir, '--force'])
    assert.equal(forceRes.code, 0, forceRes.stderr)

    // Install standalone plugins/lark-cli too and verify list sees both
    const larkInstall = await runCli([
      'plugin',
      'install',
      LARK_PLUGIN_DIR,
      '--dir',
      hubDir,
      '--json',
    ])
    assert.equal(larkInstall.code, 0, larkInstall.stderr)

    const listRes = await runCli(['plugin', 'list', '--dir', hubDir, '--json'])
    assert.equal(listRes.code, 0, listRes.stderr)
    const listedIds = (JSON.parse(listRes.stdout).plugins as Array<{ id: string }>).map((p) => p.id)
    assert.deepEqual(listedIds, ['demo-cli-plugin', 'lark-cli'])

    // Test installed plugin by id
    const testById = await runCli(['plugin', 'test', 'demo-cli-plugin', '--dir', hubDir, '--json'])
    assert.equal(testById.code, 0, testById.stderr)
    const testJson = JSON.parse(testById.stdout) as {
      ok: boolean
      protocolVersion: string
      health: { summary: string }
    }
    assert.equal(testJson.ok, true)
    assert.equal(testJson.protocolVersion, 'sa-ext/v1')
    assert.equal(testJson.health.summary, 'demo plugin healthy')

    // Test missing dir reports failure cleanly; invalid subcommand exits 64 (usage error)
    const missingDir = join(hubDir, 'does-not-exist')
    mkdirSync(join(hubDir, 'empty-dir'), { recursive: true })
    const missingTest = await runCli(['plugin', 'test', missingDir, '--dir', hubDir])
    assert.equal(missingTest.code, 1)

    // Strict --timeout validation on plugin test and plugin auth; hour & ms units accepted
    const badTestTimeout = await runCli([
      'plugin',
      'test',
      'demo-cli-plugin',
      '--dir',
      hubDir,
      '--timeout',
      'bogus',
    ])
    assert.equal(badTestTimeout.code, 64)

    const badAuthTimeout = await runCli(['plugin', 'auth', 'demo-int', '--timeout', '100ms'])
    assert.equal(badAuthTimeout.code, 64)

    for (const bad of ['bogus', '100ms', '0s', '', '1000h', '2147483648ms']) {
      const testParsed = parseCliOpts([
        'plugin',
        'test',
        'demo-cli-plugin',
        '--dir',
        hubDir,
        '--timeout',
        bad,
      ])
      await assert.rejects(
        () => runPluginCmd(testParsed.values, testParsed.positionals.slice(1)),
        UsageError,
      )
      const authParsed = parseCliOpts(['plugin', 'auth', 'demo-int', '--timeout', bad])
      await assert.rejects(
        () => runPluginCmd(authParsed.values, authParsed.positionals.slice(1)),
        UsageError,
      )
    }

    for (const valid of ['1h', '1500ms', '2147483647ms']) {
      const validParsed = parseCliOpts([
        'plugin',
        'test',
        'demo-cli-plugin',
        '--dir',
        hubDir,
        '--timeout',
        valid,
        '--json',
      ])
      const code = await runPluginCmd(validParsed.values, validParsed.positionals.slice(1))
      assert.equal(code, 0)
    }

    // Omitted --timeout resolves to undefined for plugin commands and '3600' for task watch commands
    assert.equal(parseCliOpts(['plugin', 'test', 'demo-cli-plugin']).values.timeout, undefined)
    assert.equal(parseCliOpts(['plugin', 'auth', 'demo-int']).values.timeout, undefined)
    assert.equal(parseCliOpts(['ask', 'hi', '--wait']).values.timeout, '3600')
    assert.equal(parseCliOpts(['conversation', '--follow']).values.timeout, '3600')

    const badUsage = await runCli(['plugin', 'bogus'])
    assert.equal(badUsage.code, 64)
  },
)

test(
  'superagent plugin supports --link, setup confirmation gate, logs, update, and remove without deleting dev source',
  { timeout: 30_000 },
  async () => {
    const hubDir = tempDir('sa-cli-plug-life-hub-')
    const devDir = tempDir('sa-cli-plug-life-dev-')

    writeFileSync(
      join(devDir, 'setup.mjs'),
      "import { writeFileSync } from 'node:fs'; writeFileSync('ran.txt', 'yes'); console.log('setup-step-output')\n",
      'utf8',
    )
    writeFileSync(
      join(devDir, 'index.mjs'),
      `import { createInterface } from 'node:readline'
const rl = createInterface({ input: process.stdin, crlfDelay: Infinity })
rl.on('line', (line) => {
  const msg = JSON.parse(line)
  if (msg.method === 'initialize') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 'sa-ext/v1', plugin: { name: 'link-plug', version: '1.0.0', sourceName: 'linkplug' }, capabilities: { notices: true } } }) + '\\n')
  } else if (msg.method === 'health/check') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { ok: true, summary: 'ok' } }) + '\\n')
  } else if (msg.method === 'shutdown') {
    process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: msg.id, result: { ok: true } }) + '\\n')
    process.exit(0)
  }
})
`,
      'utf8',
    )
    writeFileSync(
      join(devDir, 'plugin.yaml'),
      `id: link-plug
name: Link Plug
version: 1.0.0
sourceName: linkplug
setup:
  steps:
    - label: Write marker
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

    // Install --link with setup steps requires --yes
    const needsConfirm = await runCli([
      'plugin',
      'install',
      devDir,
      '--dir',
      hubDir,
      '--link',
      '--json',
    ])
    assert.equal(needsConfirm.code, 1)
    assert.equal(JSON.parse(needsConfirm.stdout).confirmationRequired, true)

    // With --yes, links via install.json pointer and runs setup
    const linked = await runCli([
      'plugin',
      'install',
      devDir,
      '--dir',
      hubDir,
      '--link',
      '--yes',
      '--json',
    ])
    assert.equal(linked.code, 0, linked.stderr)
    assert.equal(JSON.parse(linked.stdout).mode, 'link')
    assert.equal(existsSync(join(devDir, 'ran.txt')), true)

    // logs prints setup output
    const logs = await runCli(['plugin', 'logs', 'link-plug', '--dir', hubDir, '--json'])
    assert.equal(logs.code, 0, logs.stderr)
    assert.match(JSON.parse(logs.stdout).content, /setup-step-output/)

    // Re-run setup with --yes
    const setupRes = await runCli([
      'plugin',
      'setup',
      'link-plug',
      '--dir',
      hubDir,
      '--yes',
      '--json',
    ])
    assert.equal(setupRes.code, 0, setupRes.stderr)

    // Remove linked plugin leaves dev source directory untouched
    const rm = await runCli(['plugin', 'remove', 'link-plug', '--dir', hubDir, '--json'])
    assert.equal(rm.code, 0, rm.stderr)
    assert.equal(existsSync(join(hubDir, 'plugins', 'link-plug')), false)
    assert.equal(existsSync(join(devDir, 'plugin.yaml')), true)

    // Managed install + plugin update requires --yes when setup steps exist
    rmSync(join(devDir, 'ran.txt'), { force: true })
    const managedInstall = await runCli([
      'plugin',
      'install',
      devDir,
      '--dir',
      hubDir,
      '--yes',
      '--json',
    ])
    assert.equal(managedInstall.code, 0, managedInstall.stderr)
    const installedMarker = join(hubDir, 'plugins', 'link-plug', 'ran.txt')
    assert.equal(existsSync(installedMarker), true)
    rmSync(installedMarker)

    // Update without --yes blocks and does not execute setup commands
    const updateBlocked = await runCli(['plugin', 'update', 'link-plug', '--dir', hubDir, '--json'])
    assert.equal(updateBlocked.code, 1)
    const updateBlockedJson = JSON.parse(updateBlocked.stdout) as {
      ok: boolean
      confirmationRequired?: boolean
    }
    assert.equal(updateBlockedJson.ok, false)
    assert.equal(updateBlockedJson.confirmationRequired, true)
    assert.equal(existsSync(installedMarker), false)

    // Update with --skip-setup succeeds without --yes and does not run setup
    const updateSkip = await runCli([
      'plugin',
      'update',
      'link-plug',
      '--dir',
      hubDir,
      '--skip-setup',
      '--json',
    ])
    assert.equal(updateSkip.code, 0, updateSkip.stderr)
    assert.equal(JSON.parse(updateSkip.stdout).ok, true)
    assert.equal(existsSync(installedMarker), false)

    // Update with --yes succeeds and runs setup
    const updateApproved = await runCli([
      'plugin',
      'update',
      'link-plug',
      '--dir',
      hubDir,
      '--yes',
      '--json',
    ])
    assert.equal(updateApproved.code, 0, updateApproved.stderr)
    assert.equal(JSON.parse(updateApproved.stdout).ok, true)
    assert.equal(existsSync(installedMarker), true)

    // Install --json exits 1 when a setup step fails (!res.ok)
    writeFileSync(join(devDir, 'setup.mjs'), 'process.exit(1)\n', 'utf8')
    const failInstall = await runCli([
      'plugin',
      'install',
      devDir,
      '--dir',
      hubDir,
      '--force',
      '--yes',
      '--json',
    ])
    assert.equal(failInstall.code, 1)
    assert.equal(JSON.parse(failInstall.stdout).ok, false)

    // Missing plugin / bad source errors are consistently wrapped as JSON under --json
    const missingUpdate = await runCli([
      'plugin',
      'update',
      'no-such-plug',
      '--dir',
      hubDir,
      '--json',
    ])
    assert.equal(missingUpdate.code, 1)
    const missingUpdateJson = JSON.parse(missingUpdate.stdout) as { ok: boolean; error?: string }
    assert.equal(missingUpdateJson.ok, false)
    assert.match(missingUpdateJson.error ?? '', /not installed/)

    const missingInstall = await runCli([
      'plugin',
      'install',
      join(hubDir, 'missing-src-dir'),
      '--dir',
      hubDir,
      '--json',
    ])
    assert.equal(missingInstall.code, 1)
    const missingInstallJson = JSON.parse(missingInstall.stdout) as { ok: boolean; error?: string }
    assert.equal(missingInstallJson.ok, false)
    assert.match(missingInstallJson.error ?? '', /does not exist/)
  },
)

test(
  'superagent plugin auth, --session resume, and --logout work against an ephemeral Hub',
  { timeout: 30_000 },
  async (t) => {
    const dir = tempDir('sa-cli-plug-auth-')
    const scriptPath = join(dir, 'index.mjs')
    const beginLogPath = join(dir, 'begin-count.txt')
    writeFileSync(
      scriptPath,
      `import { appendFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
let token = null
let polls = 0
const send = (o) => process.stdout.write(JSON.stringify(o) + '\\n')
createInterface({ input: process.stdin, crlfDelay: Infinity }).on('line', (line) => {
  const msg = JSON.parse(line)
  if (msg.method === 'initialize') {
    token = msg.params?.credentials?.accessToken ?? null
    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: 'sa-ext/v1', plugin: { name: 'cli-auth', sourceName: 'cliauth' }, capabilities: { auth: { modes: ['device_code'] } } } })
  } else if (msg.method === 'initialized') {
    send({ jsonrpc: '2.0', method: 'status/update', params: { state: token ? 'connected' : 'auth_required' } })
  } else if (msg.method === 'auth/begin') {
    polls = 0
    appendFileSync(${JSON.stringify(beginLogPath)}, 'begin\\n')
    send({ jsonrpc: '2.0', id: msg.id, result: { mode: 'device_code', sessionId: 's1', verificationUrl: 'https://example.com/dev', userCode: 'CLI-9999', intervalSec: 0.5 } })
  } else if (msg.method === 'auth/poll') {
    polls += 1
    send({ jsonrpc: '2.0', id: msg.id, result: { status: 'completed', message: 'ok', credentials: { accessToken: 'cli-secret-tok', accountLabel: 'cli-user' } } })
  } else if (msg.method === 'auth/logout') {
    token = null
    send({ jsonrpc: '2.0', id: msg.id, result: { ok: true, message: 'cleared' } })
  } else if (msg.method === 'shutdown') {
    send({ jsonrpc: '2.0', id: msg.id, result: { ok: true } })
    process.exit(0)
  }
})
`,
      'utf8',
    )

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
    const token = served.hub.users.add('admin-cli', { admin: true })
    const baseUrl = `http://127.0.0.1:${(served.server.address() as AddressInfo).port}`

    await fetch(`${baseUrl}/api/v1/integrations/save`, {
      method: 'POST',
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
      body: JSON.stringify({
        integration: {
          id: 'cli-auth-inst',
          kind: 'plugin',
          name: 'CLI Auth Inst',
          enabled: true,
          settings: { command: process.execPath, args: [scriptPath] },
        },
      }),
    })

    const begin = await runCli([
      'plugin',
      'auth',
      'cli-auth-inst',
      '--hub',
      baseUrl,
      '--token',
      token,
      '--json',
    ])
    assert.equal(begin.code, 0, begin.stderr)
    const beginJson = JSON.parse(begin.stdout) as {
      ok: boolean
      mode: string
      userCode: string
      sessionId: string
    }
    assert.equal(beginJson.ok, true)
    assert.equal(beginJson.mode, 'device_code')
    assert.equal(beginJson.userCode, 'CLI-9999')
    assert.ok(beginJson.sessionId)
    assert.equal(readFileSync(beginLogPath, 'utf8').trim().split('\n').length, 1)

    // --session combined with --mode is rejected as a UsageError (exit 64)
    const sessionWithMode = parseCliOpts([
      'plugin',
      'auth',
      'cli-auth-inst',
      '--session',
      beginJson.sessionId,
      '--mode',
      'device_code',
    ])
    await assert.rejects(
      () => runPluginCmd(sessionWithMode.values, sessionWithMode.positionals.slice(1)),
      UsageError,
    )

    // Resume existing session with --session <sessionId> --json (always polls even without --wait)
    const resumed = await runCli([
      'plugin',
      'auth',
      'cli-auth-inst',
      '--session',
      beginJson.sessionId,
      '--hub',
      baseUrl,
      '--token',
      token,
      '--json',
    ])
    assert.equal(resumed.code, 0, resumed.stderr)
    const resumeJson = JSON.parse(resumed.stdout) as {
      status: string
      sessionId: string
      vault?: { accountLabel?: string }
    }
    assert.equal(resumeJson.status, 'completed')
    assert.equal(resumeJson.sessionId, beginJson.sessionId)
    assert.equal(resumeJson.vault?.accountLabel, 'cli-user')
    assert.ok(!resumed.stdout.includes('cli-secret-tok'))
    assert.equal(readFileSync(beginLogPath, 'utf8').trim().split('\n').length, 1)

    const out = await runCli([
      'plugin',
      'auth',
      'cli-auth-inst',
      '--logout',
      '--hub',
      baseUrl,
      '--token',
      token,
      '--json',
    ])
    assert.equal(out.code, 0, out.stderr)
    assert.equal(JSON.parse(out.stdout).cleared, true)
  },
)

test(
  'superagent plugin test fails with setup_required and English copy for unconfigured webhook plugin',
  { timeout: 15_000 },
  async () => {
    assert.doesNotMatch(PLUGIN_DRIVER_DESCRIPTOR.displayName, /[\u4e00-\u9fff]/)
    assert.doesNotMatch(PLUGIN_DRIVER_DESCRIPTOR.description, /[\u4e00-\u9fff]/)

    const textRes = await runCli(['plugin', 'test', WEBHOOK_PLUGIN_DIR])
    assert.equal(textRes.code, 1)
    assert.match(textRes.stdout, /^FAIL webhook /m)
    assert.match(textRes.stdout, /secret/i)
    assert.doesNotMatch(textRes.stdout, /[\u4e00-\u9fff]/)

    const jsonRes = await runCli(['plugin', 'test', WEBHOOK_PLUGIN_DIR, '--json'])
    assert.equal(jsonRes.code, 1)
    const parsed = JSON.parse(jsonRes.stdout) as {
      ok: boolean
      health: {
        ok: boolean
        state?: string
        summary: string
        remediation?: { missing?: string[]; summary?: string }
      }
    }
    assert.equal(parsed.ok, false)
    assert.equal(parsed.health.ok, false)
    assert.equal(parsed.health.state, 'setup_required')
    assert.deepEqual(parsed.health.remediation?.missing, ['secret'])
    assert.doesNotMatch(parsed.health.summary, /[\u4e00-\u9fff]/)
    assert.doesNotMatch(parsed.health.remediation?.summary ?? '', /[\u4e00-\u9fff]/)
  },
)
