import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile, spawn } from 'node:child_process'
import {
  chmodSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join, resolve } from 'node:path'
import {
  matchesManagedHubCommandLine,
  persistHubYamlPort,
  pidAlive,
  probeHealth,
  stopManaged,
} from '../../clients/cli/commands/daemon.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDir } from '../support/tmp.ts'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

function sa(
  args: string[],
  env: Record<string, string> = {},
): Promise<{ code: number; out: string; err: string }> {
  return new Promise((done) => {
    execFile(
      process.execPath,
      ['--no-warnings', CLI, ...args],
      { env: { ...process.env, ...env } },
      (err, out, errOut) =>
        done({ code: err ? Number((err as { code?: number }).code ?? 1) : 0, out, err: errOut }),
    )
  })
}

async function freePort(): Promise<number> {
  const srv = createServer()
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
  const port = (srv.address() as AddressInfo).port
  await new Promise<void>((r) => srv.close(() => r()))
  return port
}

test(
  'superagent daemon start/status/restart/stop lifecycle with health readiness',
  { timeout: 30_000 },
  async (t) => {
    const home = tempDir('sa-daemon-home-')
    const dir = join(home, '.superagent')
    const port = await freePort()
    const env = {
      HOME: home,
      SA_CLIENT_CONFIG: join(dir, 'client.json'),
      SA_INIT_NO_MAIN_SESSION: '1',
    }

    t.after(async () => {
      await sa(['daemon', 'stop', '--dir', dir], env)
    })

    const init = await sa(
      ['init', '--dir', dir, '--port', String(port), '--no-start', '--no-project', '--json'],
      env,
    )
    assert.equal(init.code, 0, init.err)

    // Stopped before start (--json returns 0 with running: false; plain status exits 1).
    const before = await sa(['daemon', 'status', '--dir', dir, '--json'], env)
    assert.equal(before.code, 0, before.err)
    const beforeBody = JSON.parse(before.out)
    assert.equal(beforeBody.running, false)
    assert.equal(beforeBody.port, port)
    const beforePlain = await sa(['daemon', 'status', '--dir', dir], env)
    assert.equal(beforePlain.code, 1)

    // Start waits until /api/v1/health is live.
    const started = await sa(['daemon', 'start', '--dir', dir, '--json'], env)
    assert.equal(started.code, 0, started.err)
    const startBody = JSON.parse(started.out)
    assert.equal(startBody.running, true)
    assert.equal(startBody.alreadyRunning, false)
    assert.equal(startBody.managed, true)
    assert.equal(startBody.external, false)
    assert.equal(startBody.port, port)
    assert.equal(startBody.hubUrl, `http://127.0.0.1:${port}`)
    assert.ok(Number.isInteger(startBody.pid) && startBody.pid > 0)

    const healthRes = await fetch(`${startBody.hubUrl}/api/v1/health`)
    assert.equal(healthRes.status, 200)
    const healthBody = (await healthRes.json()) as {
      service: string
      ok: boolean
      pid: number
      commit: string | null
      dirty: boolean
      startedAt: number
    }
    assert.equal(healthBody.service, 'superagent-hub')
    assert.equal(healthBody.pid, startBody.pid)
    // The served hub runs from this checkout, so it reports the commit it loaded at boot.
    const head = await new Promise<string>((done) => {
      execFile(
        'git',
        ['rev-parse', 'HEAD'],
        { cwd: resolve(import.meta.dirname, '../..') },
        (err, out) => done(err ? '' : out.trim()),
      )
    })
    assert.equal(healthBody.commit, head || null)
    assert.equal(typeof healthBody.dirty, 'boolean')
    assert.ok(Number.isInteger(healthBody.startedAt))

    // Idempotent start while already running.
    const again = await sa(['daemon', 'start', '--dir', dir, '--json'], env)
    assert.equal(again.code, 0, again.err)
    const againBody = JSON.parse(again.out)
    assert.equal(againBody.alreadyRunning, true)
    assert.equal(againBody.pid, startBody.pid)

    // Status reports managed running.
    const st = await sa(['daemon', 'status', '--dir', dir, '--json'], env)
    assert.equal(st.code, 0, st.err)
    const stBody = JSON.parse(st.out)
    assert.equal(stBody.running, true)
    assert.equal(stBody.managed, true)
    assert.equal(stBody.external, false)
    assert.equal(stBody.pid, startBody.pid)

    // Restart replaces the process with a fresh healthy PID.
    const restarted = await sa(['daemon', 'restart', '--dir', dir, '--json'], env)
    assert.equal(restarted.code, 0, restarted.err)
    const restartBody = JSON.parse(restarted.out)
    assert.equal(restartBody.running, true)
    assert.equal(restartBody.restarted, true)
    assert.equal(restartBody.managed, true)
    assert.notEqual(restartBody.pid, startBody.pid)

    // Stop terminates managed daemon cleanly.
    const stopped = await sa(['daemon', 'stop', '--dir', dir, '--json'], env)
    assert.equal(stopped.code, 0, stopped.err)
    const stopBody = JSON.parse(stopped.out)
    assert.equal(stopBody.stopped, true)
    assert.equal(stopBody.wasRunning, true)
    assert.equal(stopBody.pid, restartBody.pid)

    const after = await sa(['daemon', 'status', '--dir', dir, '--json'], env)
    assert.equal(after.code, 0, after.err)
    assert.equal(JSON.parse(after.out).running, false)
  },
)

test('daemon detects externally running Hub without spawning or killing it', async (t) => {
  const h = await clientHub(t)
  const port = Number(new URL(h.url).port)
  const dir = tempDir('sa-daemon-ext-')

  const st = await sa(['daemon', 'status', '--dir', dir, '--port', String(port), '--json'])
  assert.equal(st.code, 0, st.err)
  const stBody = JSON.parse(st.out)
  assert.equal(stBody.running, true)
  assert.equal(stBody.managed, false)
  assert.equal(stBody.external, true)
  assert.equal(stBody.pid, process.pid)

  const start = await sa(['daemon', 'start', '--dir', dir, '--port', String(port), '--json'])
  assert.equal(start.code, 0, start.err)
  const startBody = JSON.parse(start.out)
  assert.equal(startBody.alreadyRunning, true)
  assert.equal(startBody.external, true)
  assert.equal(startBody.managed, false)

  // Stopping daemon must not touch the external Hub.
  const stop = await sa(['daemon', 'stop', '--dir', dir, '--json'])
  assert.equal(stop.code, 0, stop.err)
  assert.equal(JSON.parse(stop.out).wasRunning, false)
  const stillUp = await fetch(`${h.url}/api/v1/health`)
  assert.equal(stillUp.status, 200)
})

test('daemon start fails fast on port conflict or broken hub.yaml', async (t) => {
  // 1. Non-SuperAgent HTTP server occupying the target port.
  const other = createServer((_req, res) => {
    res.writeHead(200, { 'content-type': 'text/plain' }).end('not superagent')
  })
  await new Promise<void>((r) => other.listen(0, '127.0.0.1', () => r()))
  t.after(() => new Promise<void>((r) => other.close(() => r())))
  const busyPort = (other.address() as AddressInfo).port

  const dir1 = tempDir('sa-daemon-busy-')
  const conflict = await sa([
    'daemon',
    'start',
    '--dir',
    dir1,
    '--port',
    String(busyPort),
    '--json',
  ])
  assert.notEqual(conflict.code, 0)
  const conflictBody = JSON.parse(conflict.out) as { ok: boolean; code: string; error: string }
  assert.equal(conflictBody.ok, false)
  assert.equal(conflictBody.code, 'error')
  assert.match(conflictBody.error, /already in use by another service/i)

  // 2. Invalid hub.yaml causes immediate exit with log excerpt.
  const dir2 = tempDir('sa-daemon-bad-')
  const port2 = await freePort()
  writeFileSync(join(dir2, 'hub.yaml'), `port: ${port2}\nmode: remote\n`)
  const bad = await sa(['daemon', 'start', '--dir', dir2, '--json'])
  assert.notEqual(bad.code, 0)
  const badBody = JSON.parse(bad.out) as { ok: boolean; code: string; error: string }
  assert.equal(badBody.ok, false)
  assert.equal(badBody.code, 'error')
  assert.match(badBody.error, /mode was removed in v0\.6/i)
})

test(
  'daemon start fails with port-mismatch error when managed daemon runs on a different port',
  { timeout: 30_000 },
  async (t) => {
    const home = tempDir('sa-daemon-mismatch-')
    const dir = join(home, '.superagent')
    const portA = await freePort()
    const portB = await freePort()
    const env = {
      HOME: home,
      SA_CLIENT_CONFIG: join(dir, 'client.json'),
      SA_INIT_NO_MAIN_SESSION: '1',
    }

    t.after(async () => {
      await sa(['daemon', 'stop', '--dir', dir], env)
    })

    const init = await sa(
      ['init', '--dir', dir, '--port', String(portA), '--no-start', '--no-project', '--json'],
      env,
    )
    assert.equal(init.code, 0, init.err)

    const started = await sa(['daemon', 'start', '--dir', dir, '--json'], env)
    assert.equal(started.code, 0, started.err)

    const mismatch = await sa(
      ['daemon', 'start', '--dir', dir, '--port', String(portB), '--json'],
      env,
    )
    assert.notEqual(mismatch.code, 0)
    const mismatchBody = JSON.parse(mismatch.out) as { ok: boolean; code: string; error: string }
    assert.equal(mismatchBody.ok, false)
    assert.equal(mismatchBody.code, 'error')
    assert.match(mismatchBody.error, /port mismatch|not responding on port/i)
    assert.match(mismatchBody.error, new RegExp(`--port ${portB}`))
  },
)

test('daemon stop and restart accurately report external Hub without killing it', async (t) => {
  const h = await clientHub(t)
  const port = Number(new URL(h.url).port)
  const dir = tempDir('sa-daemon-ext-actions-')
  writeFileSync(join(dir, 'hub.yaml'), `port: ${port}\n`)

  // daemon stop --json reports external: true and stopped: false without killing the external Hub.
  const stopJsonRes = await sa(['daemon', 'stop', '--dir', dir, '--json'])
  assert.equal(stopJsonRes.code, 0, stopJsonRes.err)
  const stopJson = JSON.parse(stopJsonRes.out)
  assert.equal(stopJson.external, true)
  assert.equal(stopJson.stopped, false)
  assert.equal(stopJson.wasRunning, false)
  assert.equal(stopJson.pid, process.pid)

  // daemon stop plain-text prints an external-Hub notice instead of "hub is not running".
  const stopPlain = await sa(['daemon', 'stop', '--dir', dir])
  assert.equal(stopPlain.code, 0, stopPlain.err)
  assert.match(stopPlain.out, /external hub is still running/i)
  assert.doesNotMatch(stopPlain.out, /hub is not running/i)

  // daemon restart --json exits non-zero and reports restarted: false, external: true.
  const restartJsonRes = await sa([
    'daemon',
    'restart',
    '--dir',
    dir,
    '--port',
    String(port),
    '--json',
  ])
  assert.notEqual(restartJsonRes.code, 0)
  const restartJson = JSON.parse(restartJsonRes.out)
  assert.equal(restartJson.restarted, false)
  assert.equal(restartJson.external, true)
  assert.equal(restartJson.managed, false)

  // daemon restart plain-text exits non-zero with an actionable error.
  const restartPlain = await sa(['daemon', 'restart', '--dir', dir, '--port', String(port)])
  assert.notEqual(restartPlain.code, 0)
  assert.match(restartPlain.err, /cannot restart external hub/i)

  // External Hub must still be alive.
  const stillUp = await fetch(`${h.url}/api/v1/health`)
  assert.equal(stillUp.status, 200)
})

test('stopManaged and daemon stop refuse to kill an unrelated process from a stale hub.pid', async (t) => {
  const dir = tempDir('sa-daemon-stale-pid-')
  const port = await freePort()
  writeFileSync(join(dir, 'hub.yaml'), `port: ${port}\n`)

  // Spawn an unrelated long-lived process and write its PID into hub.pid.
  const unrelated = spawn(process.execPath, ['-e', 'setInterval(() => {}, 1000)'], {
    stdio: 'ignore',
  })
  assert.ok(unrelated.pid)
  t.after(() => {
    try {
      unrelated.kill('SIGKILL')
    } catch {
      // Ignore already exited.
    }
  })

  const pidFile = join(dir, 'hub.pid')
  writeFileSync(pidFile, `${unrelated.pid}\n`)

  await assert.rejects(() => stopManaged(pidFile, dir, { port }), /refusing to stop pid/i)

  const stopRes = await sa(['daemon', 'stop', '--dir', dir, '--json'])
  assert.notEqual(stopRes.code, 0)
  const stopBody = JSON.parse(stopRes.out) as { ok: boolean; code: string; error: string }
  assert.equal(stopBody.ok, false)
  assert.equal(stopBody.code, 'error')
  assert.match(stopBody.error, /refusing to stop pid/i)

  // Unrelated process must still be alive.
  assert.equal(pidAlive(unrelated.pid), true)
})

test(
  'daemon restart checks target port before stopping a healthy managed Hub',
  { timeout: 30_000 },
  async (t) => {
    const home = tempDir('sa-daemon-restart-port-check-')
    const dir = join(home, '.superagent')
    const managedPort = await freePort()
    const env = {
      HOME: home,
      SA_CLIENT_CONFIG: join(dir, 'client.json'),
      SA_INIT_NO_MAIN_SESSION: '1',
    }

    t.after(async () => {
      await sa(['daemon', 'stop', '--dir', dir], env)
    })

    const init = await sa(
      ['init', '--dir', dir, '--port', String(managedPort), '--no-start', '--no-project', '--json'],
      env,
    )
    assert.equal(init.code, 0, init.err)

    const started = await sa(['daemon', 'start', '--dir', dir, '--json'], env)
    assert.equal(started.code, 0, started.err)
    const managedPid = JSON.parse(started.out).pid as number

    // 1. Target port occupied by a different external Hub -> abort without stopping managed Hub.
    const externalHub = await clientHub(t)
    const externalPort = Number(new URL(externalHub.url).port)

    const restartExt = await sa(
      ['daemon', 'restart', '--dir', dir, '--port', String(externalPort), '--json'],
      env,
    )
    assert.notEqual(restartExt.code, 0)
    const restartExtJson = JSON.parse(restartExt.out)
    assert.equal(restartExtJson.restarted, false)
    assert.equal(restartExtJson.external, true)
    assert.equal(pidAlive(managedPid), true)
    const managedHealth1 = await probeHealth(managedPort)
    assert.equal(managedHealth1.ok, true)
    assert.equal(managedHealth1.pid, managedPid)

    // 2. Target port occupied by an unrelated HTTP service -> abort without stopping managed Hub.
    const other = createServer((_req, res) => {
      res.writeHead(200, { 'content-type': 'text/plain' }).end('not superagent')
    })
    await new Promise<void>((r) => other.listen(0, '127.0.0.1', () => r()))
    t.after(() => new Promise<void>((r) => other.close(() => r())))
    const otherPort = (other.address() as AddressInfo).port

    const restartOther = await sa(
      ['daemon', 'restart', '--dir', dir, '--port', String(otherPort), '--json'],
      env,
    )
    assert.notEqual(restartOther.code, 0)
    const restartOtherBody = JSON.parse(restartOther.out) as {
      ok: boolean
      code: string
      error: string
    }
    assert.equal(restartOtherBody.ok, false)
    assert.equal(restartOtherBody.code, 'error')
    assert.match(restartOtherBody.error, /already in use by another service/i)
    assert.equal(pidAlive(managedPid), true)
    const managedHealth2 = await probeHealth(managedPort)
    assert.equal(managedHealth2.ok, true)
    assert.equal(managedHealth2.pid, managedPid)
  },
)

test('pidAlive treats POSIX zombie (Z) processes as exited so stopManaged does not stall', async (t) => {
  if (process.platform !== 'linux') {
    t.skip('Linux /proc zombie test')
    return
  }

  // Spawn a python3 parent that forks a child which exits immediately without being reaped.
  const parent = spawn(
    'python3',
    [
      '-c',
      'import os, sys, time; pid = os.fork();\nif pid == 0: os._exit(0)\nprint(pid, flush=True); time.sleep(30)',
    ],
    { stdio: ['ignore', 'pipe', 'ignore'] },
  )
  t.after(() => {
    try {
      parent.kill('SIGKILL')
    } catch {
      // Ignore already exited.
    }
  })

  const zombiePid = await new Promise<number>((resolvePid, rejectPid) => {
    let buf = ''
    parent.stdout.on('data', (chunk: Buffer) => {
      buf += chunk.toString('utf8')
      const line = buf.split('\n')[0]?.trim()
      if (line && /^\d+$/.test(line)) resolvePid(Number(line))
    })
    parent.once('error', rejectPid)
    parent.once('exit', () => rejectPid(new Error('zombie helper exited early')))
  })

  // Wait briefly until kernel marks the unreaped child as state Z in /proc/<pid>/stat.
  const deadline = Date.now() + 2000
  let isZ = false
  while (Date.now() < deadline) {
    try {
      const stat = readFileSync(`/proc/${zombiePid}/stat`, 'utf8')
      const state = stat.slice(stat.lastIndexOf(')') + 1).trimStart()[0]
      if (state === 'Z') {
        isZ = true
        break
      }
    } catch {
      // Retry briefly.
    }
    await new Promise((r) => setTimeout(r, 20))
  }
  assert.equal(isZ, true, 'expected child process to enter zombie (Z) state')

  // process.kill(pid, 0) succeeds on a zombie, but pidAlive must return false.
  assert.doesNotThrow(() => process.kill(zombiePid, 0))
  assert.equal(pidAlive(zombiePid), false)

  // stopManaged must return immediately instead of waiting 5s.
  const dir = tempDir('sa-daemon-zombie-')
  const pidFile = join(dir, 'hub.pid')
  writeFileSync(pidFile, `${zombiePid}\n`)
  const t0 = Date.now()
  const res = await stopManaged(pidFile, dir)
  assert.equal(res.wasRunning, false)
  assert.ok(Date.now() - t0 < 2000, 'stopManaged should not stall on zombie PID')
})

test('probeHealth falls back to IPv6 loopback [::1]', async (t) => {
  const srv = createServer((req, res) => {
    if (req.url === '/api/v1/health') {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ service: 'superagent-hub', ok: true, pid: process.pid }))
      return
    }
    res.writeHead(404).end()
  })
  const bound = await new Promise<boolean>((resolveBind) => {
    srv.once('error', () => resolveBind(false))
    srv.listen(0, '::1', () => resolveBind(true))
  })
  if (!bound) {
    t.skip('IPv6 loopback ::1 unavailable in this environment')
    return
  }
  t.after(() => new Promise<void>((r) => srv.close(() => r())))

  const port = (srv.address() as AddressInfo).port
  const probe = await probeHealth(port)
  assert.equal(probe.ok, true)
  assert.equal(probe.pid, process.pid)
})

test('matchesManagedHubCommandLine requires exact --dir boundaries and escapes regex metacharacters', () => {
  assert.equal(matchesManagedHubCommandLine('superagent serve --dir /tmp/sa', '/tmp/sa'), true)
  assert.equal(
    matchesManagedHubCommandLine(
      'node /opt/app/clients/cli/main.ts serve --dir=/tmp/sa --port 8787',
      '/tmp/sa',
    ),
    true,
  )
  assert.equal(
    matchesManagedHubCommandLine('superagent serve --dir   /tmp/sa --port 8787', '/tmp/sa'),
    true,
  )

  // Prefix collisions must never match.
  assert.equal(
    matchesManagedHubCommandLine('superagent serve --dir /tmp/sa-prod', '/tmp/sa'),
    false,
  )
  assert.equal(matchesManagedHubCommandLine('superagent serve --dir=/tmp/sa2', '/tmp/sa'), false)
  assert.equal(matchesManagedHubCommandLine('superagent serve --dir /tmp/sa/sub', '/tmp/sa'), false)
  assert.equal(
    matchesManagedHubCommandLine('superagent serve --dir /tmp/sa-prod --port 8787', '/tmp/sa'),
    false,
  )
  assert.equal(
    matchesManagedHubCommandLine('superagent serve --not--dir /tmp/sa', '/tmp/sa'),
    false,
  )

  // Regex metacharacters in dir path are escaped literally.
  const metaDir = '/tmp/sa+1.(test)[2]'
  assert.equal(matchesManagedHubCommandLine(`superagent serve --dir ${metaDir}`, metaDir), true)
  assert.equal(
    matchesManagedHubCommandLine('superagent serve --dir /tmp/saa1X(test)2', metaDir),
    false,
  )
})

test('matchesManagedHubCommandLine matches symlinked --dir paths symmetrically', () => {
  const root = tempDir('sa-symlink-')
  const realDir = join(root, 'real-dir')
  const linkDir = join(root, 'link-dir')
  mkdirSync(realDir)
  symlinkSync(realDir, linkDir)
  const resolvedRealDir = realpathSync(realDir)

  // Command line contains unresolved symlink while caller passes resolved realpath.
  assert.equal(
    matchesManagedHubCommandLine(`superagent serve --dir ${linkDir} --port 8787`, resolvedRealDir),
    true,
  )
  assert.equal(
    matchesManagedHubCommandLine(`superagent serve --dir=${linkDir} --port 8787`, resolvedRealDir),
    true,
  )
  // Caller passes unresolved symlink while command line contains resolved realpath.
  assert.equal(
    matchesManagedHubCommandLine(`superagent serve --dir ${resolvedRealDir}`, linkDir),
    true,
  )
  // Prefix collision on symlink still does not match.
  assert.equal(
    matchesManagedHubCommandLine(`superagent serve --dir ${linkDir}-other`, resolvedRealDir),
    false,
  )
})

test('persistHubYamlPort updates port while preserving comments and unrelated keys', () => {
  const dir = tempDir('sa-persist-port-')
  const hubYaml = join(dir, 'hub.yaml')
  const original = [
    '# SuperAgent Hub config',
    'port: 8787 # default port',
    '# Admin section',
    'admin:',
    '  token_hash: deadbeef',
    'timing:',
    '  max_retries: 4 # custom retry count',
    '',
  ].join('\n')
  writeFileSync(hubYaml, original)

  assert.equal(persistHubYamlPort(hubYaml, 8787), false)
  assert.equal(readFileSync(hubYaml, 'utf8'), original)

  assert.equal(persistHubYamlPort(hubYaml, 8788), true)
  const updated = readFileSync(hubYaml, 'utf8')
  assert.match(updated, /# SuperAgent Hub config/)
  assert.match(updated, /^port: 8788 # default port$/m)
  assert.match(updated, /# Admin section/)
  assert.match(updated, /token_hash: deadbeef/)
  assert.match(updated, /max_retries: 4 # custom retry count/)

  // Also adds port when omitted while preserving comments and keys.
  const hubYamlNoPort = join(dir, 'hub-no-port.yaml')
  writeFileSync(hubYamlNoPort, '# No port key\nadmin:\n  token_hash: cafe\n')
  assert.equal(persistHubYamlPort(hubYamlNoPort, 9001), true)
  const added = readFileSync(hubYamlNoPort, 'utf8')
  assert.match(added, /# No port key/)
  assert.match(added, /token_hash: cafe/)
  assert.match(added, /^port: 9001$/m)

  // Missing file is a no-op.
  assert.equal(persistHubYamlPort(join(dir, 'missing.yaml'), 9002), false)

  // Invalid port values are rejected without touching hub.yaml.
  const beforeInvalid = readFileSync(hubYaml, 'utf8')
  for (const invalidPort of [0, -1, 65536, 8787.5, Number.NaN, Number.POSITIVE_INFINITY]) {
    assert.throws(() => persistHubYamlPort(hubYaml, invalidPort), RangeError)
  }
  assert.equal(readFileSync(hubYaml, 'utf8'), beforeInvalid)
})

test(
  'daemon start --port persists port to hub.yaml after health check and survives restart without --port',
  { timeout: 30_000 },
  async (t) => {
    const home = tempDir('sa-daemon-persist-')
    const dir = join(home, '.superagent')
    const initialPort = await freePort()
    const overridePort = await freePort()
    const env = {
      HOME: home,
      SA_CLIENT_CONFIG: join(dir, 'client.json'),
      SA_INIT_NO_MAIN_SESSION: '1',
    }

    t.after(async () => {
      await sa(['daemon', 'stop', '--dir', dir], env)
    })

    const init = await sa(
      ['init', '--dir', dir, '--port', String(initialPort), '--no-start', '--no-project', '--json'],
      env,
    )
    assert.equal(init.code, 0, init.err)

    // Add comments and an unrelated key to verify preservation.
    const hubYaml = join(dir, 'hub.yaml')
    const withComments = `# custom header comment\n${readFileSync(hubYaml, 'utf8')}# footer comment\n`
    writeFileSync(hubYaml, withComments)

    // Starting on a busy port must fail and NOT overwrite hub.yaml.
    const blocker = createServer((_req, res) => {
      res.writeHead(200, { 'content-type': 'text/plain' }).end('occupied')
    })
    await new Promise<void>((r) => blocker.listen(0, '127.0.0.1', () => r()))
    t.after(() => new Promise<void>((r) => blocker.close(() => r())))
    const busyPort = (blocker.address() as AddressInfo).port

    const failedStart = await sa(
      ['daemon', 'start', '--dir', dir, '--port', String(busyPort), '--json'],
      env,
    )
    assert.notEqual(failedStart.code, 0)
    assert.equal(readFileSync(hubYaml, 'utf8'), withComments)

    // Starting on a free override port succeeds and updates hub.yaml while keeping comments.
    const started = await sa(
      ['daemon', 'start', '--dir', dir, '--port', String(overridePort), '--json'],
      env,
    )
    assert.equal(started.code, 0, started.err)
    const startBody = JSON.parse(started.out) as { running: boolean; port: number; pid: number }
    assert.equal(startBody.running, true)
    assert.equal(startBody.port, overridePort)

    const persistedYaml = readFileSync(hubYaml, 'utf8')
    assert.match(persistedYaml, /# custom header comment/)
    assert.match(persistedYaml, /# footer comment/)
    assert.match(persistedYaml, new RegExp(`^port: ${overridePort}$`, 'm'))

    // Subsequent restart without --port uses the persisted override port without port mismatch.
    const restarted = await sa(['daemon', 'restart', '--dir', dir, '--json'], env)
    assert.equal(restarted.code, 0, restarted.err)
    const restartBody = JSON.parse(restarted.out) as {
      running: boolean
      restarted: boolean
      port: number
      pid: number
    }
    assert.equal(restartBody.running, true)
    assert.equal(restartBody.restarted, true)
    assert.equal(restartBody.port, overridePort)
    assert.notEqual(restartBody.pid, startBody.pid)
  },
)

test(
  'daemon start --port expands ~ in SA_HUB_CONFIG and warns instead of failing when hub.yaml is read-only',
  { timeout: 30_000 },
  async (t) => {
    const home = tempDir('sa-daemon-ro-persist-')
    const dir = join(home, '.superagent')
    const cfgDir = join(home, 'custom-cfg')
    mkdirSync(cfgDir, { recursive: true })
    const initialPort = await freePort()
    const expandedPort = await freePort()
    const readOnlyPort = await freePort()
    const env = {
      HOME: home,
      SA_CLIENT_CONFIG: join(dir, 'client.json'),
      SA_INIT_NO_MAIN_SESSION: '1',
    }

    t.after(async () => {
      try {
        chmodSync(cfgDir, 0o755)
      } catch {
        // Ignore cleanup errors.
      }
      await sa(['daemon', 'stop', '--dir', dir], env)
    })

    const init = await sa(
      ['init', '--dir', dir, '--port', String(initialPort), '--no-start', '--no-project', '--json'],
      env,
    )
    assert.equal(init.code, 0, init.err)

    const customHubYaml = join(cfgDir, 'hub.yaml')
    writeFileSync(customHubYaml, readFileSync(join(dir, 'hub.yaml'), 'utf8'))

    // 1. SA_HUB_CONFIG with ~/ prefix is expanded and persisted on successful start.
    const tildeEnv = { ...env, SA_HUB_CONFIG: '~/custom-cfg/hub.yaml' }
    const startedExpanded = await sa(
      ['daemon', 'start', '--dir', dir, '--port', String(expandedPort), '--json'],
      tildeEnv,
    )
    assert.equal(startedExpanded.code, 0, startedExpanded.err)
    assert.match(readFileSync(customHubYaml, 'utf8'), new RegExp(`^port: ${expandedPort}$`, 'm'))

    const stopped = await sa(['daemon', 'stop', '--dir', dir], tildeEnv)
    assert.equal(stopped.code, 0, stopped.err)

    // 2. When the config directory is read-only, daemon start still succeeds and logs a warning.
    const beforeReadOnly = readFileSync(customHubYaml, 'utf8')
    chmodSync(cfgDir, 0o555)
    try {
      const startedRo = await sa(
        ['daemon', 'start', '--dir', dir, '--port', String(readOnlyPort), '--json'],
        tildeEnv,
      )
      assert.equal(startedRo.code, 0, startedRo.err)
      const roBody = JSON.parse(startedRo.out) as { running: boolean; port: number }
      assert.equal(roBody.running, true)
      assert.equal(roBody.port, readOnlyPort)
      assert.match(startedRo.err, /warning: failed to persist port/i)
      assert.equal(readFileSync(customHubYaml, 'utf8'), beforeReadOnly)
    } finally {
      chmodSync(cfgDir, 0o755)
    }
  },
)
