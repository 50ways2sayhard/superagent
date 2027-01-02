import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile, spawn } from 'node:child_process'
import {
  appendFileSync,
  chmodSync,
  mkdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  symlinkSync,
  truncateSync,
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

    // Stopped before start (both --json and plain status exit 1).
    const before = await sa(['daemon', 'status', '--dir', dir, '--json'], env)
    assert.equal(before.code, 1, before.err)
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

    // Status reports managed running (with hub.log path in both JSON and text).
    const st = await sa(['daemon', 'status', '--dir', dir, '--json'], env)
    assert.equal(st.code, 0, st.err)
    const stBody = JSON.parse(st.out)
    assert.equal(stBody.running, true)
    assert.equal(stBody.managed, true)
    assert.equal(stBody.external, false)
    assert.equal(stBody.pid, startBody.pid)
    assert.equal(stBody.logFile, join(dir, 'hub.log'))

    const stPlain = await sa(['daemon', 'status', '--dir', dir], env)
    assert.equal(stPlain.code, 0, stPlain.err)
    assert.match(stPlain.out, /log: .*hub\.log/)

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
    assert.equal(after.code, 1, after.err)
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
  assert.equal(stBody.logFile, null)

  const stPlain = await sa(['daemon', 'status', '--dir', dir, '--port', String(port)])
  assert.equal(stPlain.code, 0, stPlain.err)
  assert.match(stPlain.out, /external hub is running/i)
  assert.match(stPlain.out, /superagent serve/i)
  assert.doesNotMatch(stPlain.out, /log:.*hub\.log|hub\.log/)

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

  // daemon stop --json reports external: true, stopped: false, and exits 1 without killing the external Hub.
  const stopJsonRes = await sa(['daemon', 'stop', '--dir', dir, '--json'])
  assert.equal(stopJsonRes.code, 1, stopJsonRes.err)
  const stopJson = JSON.parse(stopJsonRes.out)
  assert.equal(stopJson.external, true)
  assert.equal(stopJson.stopped, false)
  assert.equal(stopJson.wasRunning, false)
  assert.equal(stopJson.pid, process.pid)

  // daemon stop plain-text writes external-Hub guidance to stderr and exits 1.
  const stopPlain = await sa(['daemon', 'stop', '--dir', dir])
  assert.equal(stopPlain.code, 1)
  assert.match(stopPlain.err, /external hub is still running/i)
  assert.doesNotMatch(stopPlain.out + stopPlain.err, /hub is not running/i)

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

test('daemon logs supports default tail, --tail, --json, missing file guidance, validation, and symlink safety', async () => {
  const dir = tempDir('sa-daemon-logs-')
  const logFile = join(dir, 'hub.log')

  // 1. Missing hub.log exits 1 with actionable guidance in text mode and structured JSON in --json mode.
  const missingPlain = await sa(['daemon', 'logs', '--dir', dir])
  assert.equal(missingPlain.code, 1)
  assert.match(missingPlain.err, /hub log not found/i)
  assert.match(missingPlain.err, /superagent daemon start/i)

  const missingJsonRes = await sa(['daemon', 'logs', '--dir', dir, '--json'])
  assert.equal(missingJsonRes.code, 1, missingJsonRes.err)
  const missingJson = JSON.parse(missingJsonRes.out)
  assert.equal(missingJson.logFile, logFile)
  assert.equal(missingJson.exists, false)
  assert.deepEqual(missingJson.lines, [])
  assert.equal(missingJson.content, '')
  assert.equal(missingJson.truncated, false)

  // 2. --json combined with --follow is rejected with UsageError (exit 64).
  const jsonFollow = await sa(['daemon', 'logs', '--dir', dir, '--json', '--follow'])
  assert.equal(jsonFollow.code, 64)
  const jsonFollowBody = JSON.parse(jsonFollow.out)
  assert.equal(jsonFollowBody.ok, false)
  assert.equal(jsonFollowBody.code, 'usage_error')

  // 3. Invalid --tail values are rejected with exit 64.
  for (const bad of ['0', '-5', 'abc', '1.5']) {
    const res = await sa(['daemon', 'logs', '--dir', dir, `--tail=${bad}`])
    assert.equal(res.code, 64, `expected exit 64 for --tail=${bad}`)
    assert.match(res.err, /invalid --tail/i)
  }

  // 4. Default tail is 100 lines; --tail 20 returns the last 20 lines in both text and JSON modes.
  const allLines = Array.from({ length: 120 }, (_, i) => `log-line-${i + 1}`)
  writeFileSync(logFile, `${allLines.join('\n')}\n`, 'utf8')

  const defaultJsonRes = await sa(['daemon', 'logs', '--dir', dir, '--json'])
  assert.equal(defaultJsonRes.code, 0, defaultJsonRes.err)
  const defaultJson = JSON.parse(defaultJsonRes.out)
  assert.equal(defaultJson.logFile, logFile)
  assert.equal(defaultJson.exists, true)
  assert.equal(defaultJson.truncated, true)
  assert.equal(defaultJson.lines.length, 100)
  assert.equal(defaultJson.lines[0], 'log-line-21')
  assert.equal(defaultJson.lines[99], 'log-line-120')
  assert.equal(defaultJson.content, `${allLines.slice(-100).join('\n')}\n`)

  const tail20Plain = await sa(['daemon', 'logs', '--dir', dir, '--tail', '20'])
  assert.equal(tail20Plain.code, 0, tail20Plain.err)
  assert.equal(tail20Plain.out, `${allLines.slice(-20).join('\n')}\n`)

  const tail200JsonRes = await sa(['daemon', 'logs', '--dir', dir, '--tail', '200', '--json'])
  assert.equal(tail200JsonRes.code, 0, tail200JsonRes.err)
  const tail200Json = JSON.parse(tail200JsonRes.out)
  assert.equal(tail200Json.truncated, false)
  assert.equal(tail200Json.lines.length, 120)

  // 5. Refuses to follow a symlinked hub.log pointing to another file.
  const symDir = tempDir('sa-daemon-logs-sym-')
  const secretFile = join(symDir, 'secret.txt')
  writeFileSync(secretFile, 'do-not-read\n', 'utf8')
  symlinkSync(secretFile, join(symDir, 'hub.log'))
  const symRes = await sa(['daemon', 'logs', '--dir', symDir])
  assert.equal(symRes.code, 1)
  assert.match(symRes.err, /symlinked log file/i)
  assert.doesNotMatch(symRes.out, /do-not-read/)

  // 6. Refuses non-regular files (e.g. a directory at hub.log).
  const dirLogRoot = tempDir('sa-daemon-logs-dir-')
  mkdirSync(join(dirLogRoot, 'hub.log'))
  const dirLogRes = await sa(['daemon', 'logs', '--dir', dirLogRoot])
  assert.equal(dirLogRes.code, 1)
  assert.match(dirLogRes.err, /not a regular file/i)
})

test('daemon logs backward-seeks across >64KiB chunks and redacts secrets', async () => {
  const dir = tempDir('sa-daemon-logs-large-')
  const logFile = join(dir, 'hub.log')

  // Build a >192 KiB log file with multi-byte UTF-8 characters so backward seek crosses multiple 64 KiB chunks.
  const pad = '日志内容-'.repeat(40)
  const totalLines = 600
  const lines = Array.from({ length: totalLines }, (_, i) =>
    i === totalLines - 2
      ? `line-${i + 1} Authorization: Bearer supersecret_token_value_12345 sk-secretkey1234567890`
      : i === totalLines - 1
        ? `line-${i + 1} token=ghp_1234567890abcdef1234567890abcdef 中文末尾`
        : `line-${i + 1} ${pad}`,
  )
  writeFileSync(logFile, `${lines.join('\n')}\n`, 'utf8')

  const res = await sa(['daemon', 'logs', '--dir', dir, '--tail', '5', '--json'])
  assert.equal(res.code, 0, res.err)
  const body = JSON.parse(res.out) as {
    exists: boolean
    truncated: boolean
    lines: string[]
    content: string
  }
  assert.equal(body.exists, true)
  assert.equal(body.truncated, true)
  assert.equal(body.lines.length, 5)
  assert.match(body.lines[0], /^line-596 /)
  assert.match(body.lines[3], /^line-599 Authorization: Bearer \[REDACTED\] \[REDACTED_KEY\]$/)
  assert.match(body.lines[4], /^line-600 token=\[REDACTED_GH_TOKEN\] 中文末尾$/)
  assert.doesNotMatch(
    body.content,
    /supersecret_token_value_12345|sk-secretkey1234567890|ghp_1234567890/,
  )
  assert.ok(!body.content.includes('\uFFFD'), 'backward seek must not corrupt UTF-8 characters')

  const plainRes = await sa(['daemon', 'logs', '--dir', dir, '--tail', '2'])
  assert.equal(plainRes.code, 0, plainRes.err)
  assert.doesNotMatch(
    plainRes.out,
    /supersecret_token_value_12345|sk-secretkey1234567890|ghp_1234567890/,
  )
  assert.match(plainRes.out, /\[REDACTED\]/)
  assert.match(plainRes.out, /中文末尾/)
})

test('daemon logs --follow streams split UTF-8, handles inode rotation and truncation, redacts secrets, and exits 143 on SIGTERM', async (t) => {
  const dir = tempDir('sa-daemon-logs-follow-rotate-')
  const logFile = join(dir, 'hub.log')
  writeFileSync(logFile, 'start-1\n', 'utf8')

  const child = spawn(
    process.execPath,
    ['--no-warnings', CLI, 'daemon', 'logs', '--dir', dir, '--tail', '5', '--follow'],
    { stdio: ['ignore', 'pipe', 'pipe'] },
  )
  t.after(() => {
    try {
      child.kill('SIGKILL')
    } catch {
      // Ignore already exited.
    }
  })

  let out = ''
  let err = ''
  child.stdout.on('data', (chunk: Buffer) => {
    out += chunk.toString('utf8')
  })
  child.stderr.on('data', (chunk: Buffer) => {
    err += chunk.toString('utf8')
  })

  const waitForOutput = async (needle: string, timeoutMs = 5000) => {
    const deadline = Date.now() + timeoutMs
    while (Date.now() < deadline) {
      if (out.includes(needle)) return
      await new Promise((r) => setTimeout(r, 25))
    }
    assert.fail(`timed out waiting for "${needle}" in output:\n${out}\nstderr:\n${err}`)
  }

  await waitForOutput('start-1\n')

  // 1. Split a multi-byte UTF-8 sequence across two separate appends to exercise StringDecoder('utf8').
  const utf8Buf = Buffer.from('中文流测试 Bearer follow_secret_token_999\n', 'utf8')
  appendFileSync(logFile, utf8Buf.subarray(0, 4))
  await new Promise((r) => setTimeout(r, 150))
  appendFileSync(logFile, utf8Buf.subarray(4))
  await waitForOutput('中文流测试 Bearer [REDACTED]\n')
  assert.ok(!out.includes('\uFFFD'), `unexpected UTF-8 replacement char in:\n${out}`)
  assert.doesNotMatch(out, /follow_secret_token_999/)

  // 2. Rotate hub.log via rename + recreate (new inode).
  renameSync(logFile, join(dir, 'hub.log.1'))
  writeFileSync(logFile, 'after-rotate-1-padding-for-truncate-check\n', 'utf8')
  await waitForOutput('after-rotate-1-padding-for-truncate-check\n')

  // 3. Copytruncate in place (same inode, smaller size).
  truncateSync(logFile, 0)
  appendFileSync(logFile, 'after-truncate-1\n', 'utf8')
  await waitForOutput('after-truncate-1\n')

  // 4. Terminate with SIGTERM and expect exit code 143.
  const exitCode = await new Promise<number | null>((resolveExit) => {
    child.once('exit', (code) => resolveExit(code))
    child.kill('SIGTERM')
  })
  assert.equal(exitCode, 143, `stderr: ${err}`)
})

test('daemon logs --follow streams appended lines and exits 130 on SIGINT', async (t) => {
  const dir = tempDir('sa-daemon-logs-follow-')
  const logFile = join(dir, 'hub.log')
  writeFileSync(logFile, 'init-1\ninit-2\ninit-3\n', 'utf8')

  const child = spawn(
    process.execPath,
    ['--no-warnings', CLI, 'daemon', 'logs', '--dir', dir, '--tail', '2', '--follow'],
    { stdio: ['ignore', 'pipe', 'pipe'] },
  )
  t.after(() => {
    try {
      child.kill('SIGKILL')
    } catch {
      // Ignore already exited.
    }
  })

  let out = ''
  let err = ''
  child.stdout.on('data', (chunk: Buffer) => {
    out += chunk.toString('utf8')
  })
  child.stderr.on('data', (chunk: Buffer) => {
    err += chunk.toString('utf8')
  })

  const waitForOutput = async (needle: string, timeoutMs = 5000) => {
    const deadline = Date.now() + timeoutMs
    while (Date.now() < deadline) {
      if (out.includes(needle)) return
      await new Promise((r) => setTimeout(r, 25))
    }
    assert.fail(`timed out waiting for "${needle}" in output:\n${out}\nstderr:\n${err}`)
  }

  // Wait for initial tail output (only last 2 lines).
  await waitForOutput('init-3\n')
  assert.equal(out, 'init-2\ninit-3\n')

  // Append new lines and verify they stream cleanly.
  appendFileSync(logFile, 'live-4\nlive-5\n', 'utf8')
  await waitForOutput('live-5\n')
  assert.equal(out, 'init-2\ninit-3\nlive-4\nlive-5\n')

  // Interrupt with SIGINT and expect clean exit code 130.
  const exitCode = await new Promise<number | null>((resolveExit) => {
    child.once('exit', (code) => resolveExit(code))
    child.kill('SIGINT')
  })
  assert.equal(exitCode, 130, `stderr: ${err}`)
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
