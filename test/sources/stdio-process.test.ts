// Unit tests for shared stdio child-process helpers (env allowlist, stderr tail, pending RPCs, termination).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawn, type ChildProcess } from 'node:child_process'
import { EventEmitter } from 'node:events'
import { buildPluginEnv } from '../../src/adapters/sources/plugin/client.ts'
import {
  MAX_STDERR_BYTES,
  PendingRpcTracker,
  SAFE_STDIO_ENV_KEYS,
  StderrTailBuffer,
  buildSafeStdioEnv,
  terminateChildProcess,
} from '../../src/adapters/sources/stdio-process.ts'
import { SA_EXT_PROTOCOL_VERSION } from '../../src/protocol/extension.ts'

test('buildSafeStdioEnv filters baseEnv to the 20-key allowlist and overlays extraEnv and customEnv', () => {
  assert.equal(SAFE_STDIO_ENV_KEYS.length, 20)

  const baseEnv: NodeJS.ProcessEnv = {
    PATH: '/usr/bin:/bin',
    HOME: '/home/tester',
    HTTPS_PROXY: 'http://proxy.local:8080',
    SA_HUB_INTERNAL_SECRET: 'top-secret',
    GITHUB_TOKEN: 'ghp_secret',
    UNLISTED_VAR: 'nope',
  }

  const env = buildSafeStdioEnv(
    baseEnv,
    { SA_INTEGRATION_ID: 'ext-1', OMITTED: undefined, OVERRIDDEN: 'from-extra' },
    { CUSTOM_FLAG: '1', OVERRIDDEN: 'from-custom', HOME: '/custom/home' },
  )

  assert.equal(env.PATH, '/usr/bin:/bin')
  assert.equal(env.HTTPS_PROXY, 'http://proxy.local:8080')
  assert.equal(env.HOME, '/custom/home')
  assert.equal(env.SA_INTEGRATION_ID, 'ext-1')
  assert.equal(env.OVERRIDDEN, 'from-custom')
  assert.equal(env.CUSTOM_FLAG, '1')
  assert.equal('OMITTED' in env, false)
  assert.equal('SA_HUB_INTERNAL_SECRET' in env, false)
  assert.equal('GITHUB_TOKEN' in env, false)
  assert.equal('UNLISTED_VAR' in env, false)
})

test('buildPluginEnv delegates to buildSafeStdioEnv with SA_INTEGRATION_ID, SA_PROTOCOL_VERSION, and optional SA_DATA_DIR', () => {
  const baseEnv: NodeJS.ProcessEnv = {
    PATH: '/usr/bin',
    SA_HUB_INTERNAL_SECRET: 'do-not-leak',
  }

  const withoutDataDir = buildPluginEnv('plug-1', { CUSTOM: 'ok' }, baseEnv)
  assert.equal(withoutDataDir.PATH, '/usr/bin')
  assert.equal(withoutDataDir.SA_INTEGRATION_ID, 'plug-1')
  assert.equal(withoutDataDir.SA_PROTOCOL_VERSION, SA_EXT_PROTOCOL_VERSION)
  assert.equal('SA_DATA_DIR' in withoutDataDir, false)
  assert.equal(withoutDataDir.CUSTOM, 'ok')
  assert.equal('SA_HUB_INTERNAL_SECRET' in withoutDataDir, false)

  const withDataDir = buildPluginEnv('plug-2', undefined, baseEnv, '/tmp/plugin-data')
  assert.equal(withDataDir.SA_INTEGRATION_ID, 'plug-2')
  assert.equal(withDataDir.SA_PROTOCOL_VERSION, SA_EXT_PROTOCOL_VERSION)
  assert.equal(withDataDir.SA_DATA_DIR, '/tmp/plugin-data')
})

test('StderrTailBuffer retains the last maxBytes across Buffer/string appends and trims cleanly', () => {
  assert.equal(MAX_STDERR_BYTES, 4 * 1024)

  const buf = new StderrTailBuffer(10)
  buf.append('')
  buf.append(Buffer.alloc(0))
  assert.equal(buf.trimmed(), '')

  buf.append('  hello ')
  buf.append(Buffer.from('world  ', 'utf8'))
  // "  hello world  " is 15 bytes -> last 10 bytes are "lo world  "
  assert.equal(buf.toString(), 'lo world  ')
  assert.equal(buf.trimmed(), 'lo world')
  assert.equal(buf.trimmed(5), 'world')
  assert.equal(buf.trimmed(0), '')
  assert.equal(buf.trimmed(-3), '')

  // Single oversized chunk retains only its tail.
  buf.append('0123456789abcdef')
  assert.equal(buf.toString(), '6789abcdef')

  // Multi-byte UTF-8 truncation drops any orphaned leading continuation bytes cleanly.
  const utf8Buf = new StderrTailBuffer(5)
  utf8Buf.append('€€€') // each '€' is 3 bytes (9 bytes total) -> last 5 bytes contain 2 continuation bytes + '€'
  assert.equal(utf8Buf.toString(), '€')

  buf.clear()
  assert.equal(buf.trimmed(), '')
})

test('PendingRpcTracker allocates sequential IDs, settles by ID, times out, and drains on failAll', async () => {
  const tracker = new PendingRpcTracker<string>()
  const id1 = tracker.nextId()
  const id2 = tracker.nextId()
  const id3 = tracker.nextId()
  assert.deepEqual([id1, id2, id3], [1, 2, 3])

  // Resolve by ID
  const p1 = tracker.register(id1, 5_000, () => new Error('unexpected timeout'))
  assert.equal(tracker.has(id1), true)
  assert.equal(tracker.size, 1)
  assert.equal(tracker.resolve(id1, 'ok-1'), true)
  assert.equal(tracker.resolve(id1, 'duplicate'), false)
  assert.equal(await p1, 'ok-1')
  assert.equal(tracker.size, 0)

  // Reject by ID
  const p2 = tracker.register(id2, 5_000, () => new Error('unexpected timeout'))
  assert.equal(tracker.reject(id2, new Error('rpc-failed')), true)
  assert.equal(tracker.reject(999, new Error('missing')), false)
  await assert.rejects(p2, /rpc-failed/)

  // Per-request timeout with custom error metadata (keep event loop alive since tracker timers are unref'd)
  const keepAlive = setTimeout(() => {}, 1_000)
  try {
    const p3 = tracker.register(id3, 25, () =>
      Object.assign(new Error('timed out'), { status: 504, transient: true }),
    )
    await assert.rejects(p3, (err: Error & { status?: number; transient?: boolean }) => {
      assert.match(err.message, /timed out/)
      assert.equal(err.status, 504)
      assert.equal(err.transient, true)
      return true
    })
  } finally {
    clearTimeout(keepAlive)
  }
  assert.equal(tracker.size, 0)

  // Bulk drain via failAll
  const id4 = tracker.nextId()
  const id5 = tracker.nextId()
  const p4 = tracker.register(id4, 5_000, () => new Error('timeout'))
  const p5 = tracker.register(id5, 5_000, () => new Error('timeout'))
  assert.equal(tracker.size, 2)
  tracker.failAll(new Error('process exited'))
  assert.equal(tracker.size, 0)
  await assert.rejects(p4, /process exited/)
  await assert.rejects(p5, /process exited/)
})

test('terminateChildProcess exits cleanly on stdin EOF during gracefulStopMs', async () => {
  const proc = spawn(
    process.execPath,
    ['-e', 'process.stdin.resume(); process.stdin.on("end", () => process.exit(0))'],
    {
      stdio: ['pipe', 'pipe', 'pipe'],
    },
  )
  const exitInfo = new Promise<{ code: number | null; signal: NodeJS.Signals | null }>(
    (resolve) => {
      proc.once('exit', (code, signal) => resolve({ code, signal }))
    },
  )

  await terminateChildProcess(proc, { gracefulStopMs: 1_000, sigkillDelayMs: 500 })
  const info = await exitInfo
  assert.equal(info.code, 0)
  assert.equal(info.signal, null)

  // Calling terminateChildProcess again on an already-exited process resolves immediately.
  await terminateChildProcess(proc, { gracefulStopMs: 1_000, sigkillDelayMs: 500 })
})

test('terminateChildProcess sends SIGTERM and escalates to SIGKILL when SIGTERM is ignored', async () => {
  const proc = spawn(
    process.execPath,
    [
      '-e',
      'process.on("SIGTERM", () => { process.stdout.write("got-sigterm\\n") }); process.stdout.write("ready\\n"); setInterval(() => {}, 60_000)',
    ],
    { stdio: ['pipe', 'pipe', 'pipe'] },
  )

  let sawSigterm = false
  await new Promise<void>((resolve) => {
    let buf = ''
    proc.stdout.on('data', (chunk: Buffer) => {
      buf += chunk.toString('utf8')
      if (buf.includes('got-sigterm')) sawSigterm = true
      if (buf.includes('ready')) resolve()
    })
  })

  const exitInfo = new Promise<{ code: number | null; signal: NodeJS.Signals | null }>(
    (resolve) => {
      proc.once('exit', (code, signal) => resolve({ code, signal }))
    },
  )

  await terminateChildProcess(proc, { gracefulStopMs: 30, sigkillDelayMs: 80 })
  const info = await exitInfo
  assert.equal(sawSigterm, true, 'expected child to receive SIGTERM before SIGKILL')
  assert.equal(info.signal, 'SIGKILL')
})

test('terminateChildProcess resolves promptly on spawn ENOENT and error events without hanging', async () => {
  const proc = spawn('/nonexistent-superagent-binary-enoent-check', [], {
    stdio: ['pipe', 'pipe', 'pipe'],
  })
  const errorPromise = new Promise<NodeJS.ErrnoException>((resolve) => {
    proc.once('error', (err) => resolve(err as NodeJS.ErrnoException))
  })

  const startedAt = Date.now()
  await terminateChildProcess(proc, { gracefulStopMs: 5_000, sigkillDelayMs: 5_000 })
  const elapsedMs = Date.now() - startedAt
  assert.ok(elapsedMs < 500, `expected immediate resolve on ENOENT, took ${elapsedMs}ms`)

  const err = await errorPromise
  assert.equal(err.code, 'ENOENT')

  // Calling again after the error event has fired must also resolve immediately.
  const startedAgain = Date.now()
  await terminateChildProcess(proc, { gracefulStopMs: 5_000, sigkillDelayMs: 5_000 })
  assert.ok(Date.now() - startedAgain < 500)

  // Also verify error listener settles and cleans up when pid is defined.
  const fakeProc = Object.assign(new EventEmitter(), {
    pid: 999_999,
    exitCode: null,
    signalCode: null,
    stdin: { end() {} },
    kill() {
      return true
    },
  }) as unknown as ChildProcess

  const termPromise = terminateChildProcess(fakeProc, {
    gracefulStopMs: 5_000,
    sigkillDelayMs: 5_000,
  })
  fakeProc.emit('error', new Error('synthetic spawn error'))
  await termPromise
  assert.equal(fakeProc.listenerCount('exit'), 0)
  assert.equal(fakeProc.listenerCount('error'), 0)
  assert.equal(fakeProc.listenerCount('close'), 0)
})
