// Terminal end-to-end tests: binary WS transport, TerminalManager lifecycle,
// grace-period replay, kill escalation, caps, and auth gates. PTYs are faked;
// the wire protocol and hub integration are real.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import type { Duplex } from 'node:stream'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { TerminalManager } from '../../src/adapters/terminal/manager.ts'
import type { PtyProcess, PtyProvider, PtySpawnOptions } from '../../src/adapters/terminal/types.ts'
import { AcceptAllMainSession, ScriptedAgent, tempDbPath } from '../support/fakes.ts'

class FakePty implements PtyProcess {
  pid: number
  written: Buffer[] = []
  resizes: { cols: number; rows: number }[] = []
  killSignals: string[] = []
  killed = false
  private dataCbs: ((d: Uint8Array) => void)[] = []
  private exitCbs: ((e: { exitCode: number; signal?: number }) => void)[] = []
  constructor(pid: number) {
    this.pid = pid
  }
  write(data: string | Uint8Array) {
    this.written.push(
      typeof data === 'string'
        ? Buffer.from(data, 'utf8')
        : Buffer.from(data.buffer, data.byteOffset, data.byteLength),
    )
  }
  resize(cols: number, rows: number) {
    this.resizes.push({ cols, rows })
  }
  kill(signal?: string) {
    this.killed = true
    this.killSignals.push(signal ?? 'SIGHUP')
  }
  onData(cb: (d: Uint8Array) => void) {
    this.dataCbs.push(cb)
  }
  onExit(cb: (e: { exitCode: number; signal?: number }) => void) {
    this.exitCbs.push(cb)
  }
  emitData(text: string) {
    const bytes = new TextEncoder().encode(text)
    for (const cb of this.dataCbs) cb(bytes)
  }
  emitExit(code = 0, signal?: number) {
    for (const cb of this.exitCbs) cb({ exitCode: code, signal })
  }
}

class FakePtyProvider implements PtyProvider {
  available = true
  spawnLog: PtySpawnOptions[] = []
  procs: FakePty[] = []
  spawn(options: PtySpawnOptions): PtyProcess {
    this.spawnLog.push(options)
    const proc = new FakePty(1000 + this.procs.length)
    this.procs.push(proc)
    return proc
  }
}

async function terminalHub(
  t: { after(fn: () => Promise<void> | void): void },
  opts: {
    graceMs?: number
    killEscalationMs?: number
    maxSessions?: number
    available?: boolean
  } = {},
) {
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'x' },
    { type: 'report', status: 'ready', summary: 'ok' },
  ])
  const dbPath = tempDbPath()
  const provider = new FakePtyProvider()
  provider.available = opts.available !== false
  const audit: { event: string; fields: Record<string, unknown> }[] = []
  const terminal = new TerminalManager({
    ptyProvider: provider,
    graceMs: opts.graceMs ?? 60_000,
    killEscalationMs: opts.killEscalationMs ?? 40,
    maxSessions: opts.maxSessions ?? 8,
    log: (event, fields) => audit.push({ event, fields }),
  })
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: dbPath + '.work' }),
  })
  const api = createClientApi(hub.apiDeps, { terminal })
  hub.start({ pumpMs: 20 })
  const server = createServer((req, res) => {
    if (req.url?.startsWith('/api/')) return api.clientApi(req, res)
    res.writeHead(404).end()
  })
  const sockets = new Set<Duplex>()
  server.on('upgrade', (req, socket, head) => {
    sockets.add(socket)
    socket.once('close', () => sockets.delete(socket))
    if (req.url?.startsWith('/api/v1/terminal/ws')) return api.terminalWs(req, socket, head)
    if (req.url?.startsWith('/api/v1/ws')) return api.clientWs(req, socket, head)
    socket.end('HTTP/1.1 404 Not Found\r\n\r\n')
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  t.after(async () => {
    for (const s of sockets) s.destroy()
    server.closeAllConnections()
    await new Promise<void>((r) => server.close(() => r()))
    await terminal.close()
    await hub.close()
  })
  const port = (server.address() as AddressInfo).port
  return {
    hub,
    terminal,
    provider,
    audit,
    url: `http://127.0.0.1:${port}`,
    wsUrl: `ws://127.0.0.1:${port}`,
    tokens: {
      alice: hub.users.add('alice', { admin: true }),
      bob: hub.users.add('bob'),
    },
  }
}

async function post(url: string, path: string, body: unknown, token?: string) {
  const res = await fetch(url + path, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: JSON.stringify(body),
  })
  const text = await res.text()
  return { status: res.status, body: text ? JSON.parse(text) : null }
}

interface TestWs {
  ws: WebSocket
  binary: Uint8Array[]
  texts: unknown[]
  closed: Promise<void>
  waitBinary(n: number, timeoutMs?: number): Promise<void>
  waitText(pred: (m: any) => boolean, timeoutMs?: number): Promise<any>
}

function connectWs(wsUrl: string, sessionId: string, token: string): Promise<TestWs> {
  return new Promise((resolveConn, rejectConn) => {
    const ws = new WebSocket(`${wsUrl}/api/v1/terminal/ws?sessionId=${sessionId}&token=${token}`)
    ws.binaryType = 'arraybuffer'
    const binary: Uint8Array[] = []
    const texts: unknown[] = []
    let closedResolve!: () => void
    const closed = new Promise<void>((r) => (closedResolve = r))
    ws.addEventListener('message', (ev) => {
      if (typeof ev.data === 'string') {
        try {
          texts.push(JSON.parse(ev.data))
        } catch {
          // ignore
        }
      } else {
        binary.push(new Uint8Array(ev.data as ArrayBuffer))
      }
    })
    ws.addEventListener('close', () => closedResolve())
    ws.addEventListener('error', () => rejectConn(new Error('ws error')))
    ws.addEventListener('open', () => {
      resolveConn({
        ws,
        binary,
        texts,
        closed,
        async waitBinary(n, timeoutMs = 2000) {
          const start = Date.now()
          while (binary.length < n) {
            if (Date.now() - start > timeoutMs)
              throw new Error(`timeout waiting for ${n} binary frames, got ${binary.length}`)
            await new Promise((r) => setTimeout(r, 5))
          }
        },
        async waitText(pred, timeoutMs = 2000) {
          const start = Date.now()
          for (;;) {
            const hit = texts.find(pred)
            if (hit) return hit
            if (Date.now() - start > timeoutMs) throw new Error('timeout waiting for text frame')
            await new Promise((r) => setTimeout(r, 5))
          }
        },
      })
    })
  })
}

function wsBinaryText(frames: Uint8Array[]): string {
  return Buffer.concat(
    frames.map((f) => Buffer.from(f.buffer, f.byteOffset, f.byteLength)),
  ).toString('utf8')
}

test('terminal sessions: auth gates, unavailable provider, caps, create/list/delete lifecycle', async (t) => {
  const h = await terminalHub(t)

  // Non-admin rejected on all RPC ops.
  const createBob = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/' },
    h.tokens.bob,
  )
  assert.equal(createBob.status, 403)
  const listBob = await post(h.url, '/api/v1/terminal/sessions', {}, h.tokens.bob)
  assert.equal(listBob.status, 403)
  const delBob = await post(
    h.url,
    '/api/v1/terminal/sessions/delete',
    { sessionId: 'x' },
    h.tokens.bob,
  )
  assert.equal(delBob.status, 403)

  // Unauthenticated rejected.
  const noAuth = await post(h.url, '/api/v1/terminal/sessions/create', {})
  assert.equal(noAuth.status, 401)

  // Admin creates with cwd validation.
  const badCwd = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/no/such/dir/xyz' },
    h.tokens.alice,
  )
  assert.equal(badCwd.status, 400)
  const created = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/', cols: 100, rows: 30 },
    h.tokens.alice,
  )
  assert.equal(created.status, 200)
  assert.equal(created.body.cols, 100)
  assert.equal(created.body.rows, 30)
  assert.equal(created.body.exited, false)
  assert.ok(h.provider.spawnLog[0].env.TERM === 'xterm-256color')
  assert.ok(h.provider.spawnLog[0].env.COLORTERM === 'truecolor')
  assert.deepEqual(h.provider.spawnLog[0].args, ['-l'])
  // cols/rows are clamped.
  const clamped = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/', cols: 1, rows: 9999 },
    h.tokens.alice,
  )
  assert.equal(clamped.body.cols, 20)
  assert.equal(clamped.body.rows, 200)

  // RESTful list.
  const listRes = await fetch(`${h.url}/api/v1/terminal/sessions`, {
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(listRes.status, 200)
  const listBody = (await listRes.json()) as { sessions: { sessionId: string }[] }
  assert.equal(listBody.sessions.length, 2)

  // REST POST with a bare `{}` body still creates a session (defaults).
  const restCreate = await fetch(`${h.url}/api/v1/terminal/sessions`, {
    method: 'POST',
    headers: { authorization: `Bearer ${h.tokens.alice}`, 'content-type': 'application/json' },
    body: '{}',
  })
  assert.equal(restCreate.status, 200)
  const restCreateBody = (await restCreate.json()) as { sessionId: string; exited: boolean }
  assert.ok(restCreateBody.sessionId)
  assert.equal(restCreateBody.exited, false)
  const listAfter = await fetch(`${h.url}/api/v1/terminal/sessions`, {
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  const listAfterBody = (await listAfter.json()) as { sessions: { sessionId: string }[] }
  assert.equal(listAfterBody.sessions.length, 3)

  // Audit log has creation metadata but no terminal content.
  const createdLog = h.audit.find((a) => a.event === 'terminal.created')
  assert.ok(createdLog)
  assert.equal(createdLog.fields.user, 'alice')
  assert.ok(typeof createdLog.fields.pid === 'number')

  // RESTful DELETE.
  const del = await fetch(`${h.url}/api/v1/terminal/sessions/${created.body.sessionId}`, {
    method: 'DELETE',
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(del.status, 200)
  const delMissing = await fetch(`${h.url}/api/v1/terminal/sessions/nope`, {
    method: 'DELETE',
    headers: { authorization: `Bearer ${h.tokens.alice}` },
  })
  assert.equal(delMissing.status, 404)

  // RPC delete removes the other one.
  const del2 = await post(
    h.url,
    '/api/v1/terminal/sessions/delete',
    { sessionId: clamped.body.sessionId },
    h.tokens.alice,
  )
  assert.equal(del2.status, 200)
  const closedLog = h.audit.find((a) => a.event === 'terminal.closed')
  assert.ok(closedLog)
})

test('terminal ws: binary round-trip, resize, ping/pong, exit propagation', async (t) => {
  const h = await terminalHub(t)
  const created = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/' },
    h.tokens.alice,
  )
  const sessionId = created.body.sessionId as string

  const conn = await connectWs(h.wsUrl, sessionId, h.tokens.alice)
  // Server -> client binary.
  h.provider.procs[0].emitData('hello terminal')
  await conn.waitBinary(1)
  assert.ok(wsBinaryText(conn.binary).includes('hello terminal'))

  // Client -> server binary input.
  conn.ws.send(new TextEncoder().encode('echo hi\r'))
  await new Promise((r) => setTimeout(r, 30))
  const inputText = Buffer.concat(h.provider.procs[0].written).toString('utf8')
  assert.ok(inputText.includes('echo hi\r'))

  // resize JSON control frame.
  conn.ws.send(JSON.stringify({ type: 'resize', cols: 132, rows: 43 }))
  await new Promise((r) => setTimeout(r, 30))
  assert.deepEqual(h.provider.procs[0].resizes.at(-1), { cols: 132, rows: 43 })
  assert.equal(h.terminal.getSession(sessionId)?.cols, 132)

  // ping -> pong.
  conn.ws.send(JSON.stringify({ type: 'ping' }))
  await conn.waitText((m) => m?.type === 'pong')

  // exit propagates as JSON frame.
  h.provider.procs[0].emitExit(3)
  const exitMsg = await conn.waitText((m) => m?.type === 'exit')
  assert.equal(exitMsg.code, 3)
  assert.equal(h.terminal.getSession(sessionId)?.exited, true)
  conn.ws.close()
  await conn.closed
})

test('terminal ws: auth gates on upgrade', async (t) => {
  const h = await terminalHub(t)
  const created = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/' },
    h.tokens.alice,
  )
  const sessionId = created.body.sessionId as string

  const tryConnect = (query: string) =>
    new Promise<number>((resolveStatus) => {
      const ws = new WebSocket(`${h.wsUrl}/api/v1/terminal/ws?${query}`)
      ws.addEventListener('open', () => {
        ws.close()
        resolveStatus(101)
      })
      ws.addEventListener('error', () => resolveStatus(0)) // handshake failed
    })

  assert.equal(await tryConnect(`sessionId=${sessionId}&token=${h.tokens.bob}`), 0) // non-admin 403
  assert.equal(await tryConnect(`sessionId=${sessionId}`), 0) // missing token 401
  assert.equal(await tryConnect(`sessionId=${sessionId}&token=bad`), 0)
  assert.equal(await tryConnect(`sessionId=missing&token=${h.tokens.alice}`), 0) // 404
  assert.equal(await tryConnect(`token=${h.tokens.alice}`), 0) // missing sessionId 400
})

test('disconnect grace period preserves output in replay buffer; re-attach replays', async (t) => {
  const h = await terminalHub(t, { graceMs: 120 })
  const created = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/' },
    h.tokens.alice,
  )
  const sessionId = created.body.sessionId as string

  const conn1 = await connectWs(h.wsUrl, sessionId, h.tokens.alice)
  h.provider.procs[0].emitData('before-drop ')
  await conn1.waitBinary(1)
  conn1.ws.close()
  await conn1.closed
  await new Promise((r) => setTimeout(r, 30))

  // PTY still alive during grace; output keeps accumulating.
  assert.equal(h.provider.procs[0].killed, false)
  h.provider.procs[0].emitData('while-detached')

  // Re-attach replays buffered bytes immediately (single merged frame).
  const conn2 = await connectWs(h.wsUrl, sessionId, h.tokens.alice)
  await conn2.waitBinary(1)
  const replayed = wsBinaryText(conn2.binary)
  assert.ok(replayed.includes('before-drop'))
  assert.ok(replayed.includes('while-detached'))
  conn2.ws.close()
  await conn2.closed

  // After graceMs with no attachment the session is auto-deleted.
  await new Promise((r) => setTimeout(r, 200))
  assert.equal(h.terminal.getSession(sessionId), null)
  assert.equal(h.provider.procs[0].killed, true)
  const graceLog = h.audit.find(
    (a) => a.event === 'terminal.closed' && a.fields.reason === 'disconnect_grace_expired',
  )
  assert.ok(graceLog)
})

test('kill escalation: SIGHUP first then SIGKILL when the process does not exit', async (t) => {
  const h = await terminalHub(t, { killEscalationMs: 40 })
  const created = await post(
    h.url,
    '/api/v1/terminal/sessions/create',
    { cwd: '/' },
    h.tokens.alice,
  )
  await post(
    h.url,
    '/api/v1/terminal/sessions/delete',
    { sessionId: created.body.sessionId },
    h.tokens.alice,
  )
  assert.deepEqual(h.provider.procs[0].killSignals, ['SIGHUP'])
  await new Promise((r) => setTimeout(r, 90))
  assert.deepEqual(h.provider.procs[0].killSignals, ['SIGHUP', 'SIGKILL'])
})

test('session concurrency cap rejects with 429', async (t) => {
  const h = await terminalHub(t, { maxSessions: 1 })
  const first = await post(h.url, '/api/v1/terminal/sessions/create', { cwd: '/' }, h.tokens.alice)
  assert.equal(first.status, 200)
  const second = await post(h.url, '/api/v1/terminal/sessions/create', { cwd: '/' }, h.tokens.alice)
  assert.equal(second.status, 429)
  assert.equal(second.body.error, 'terminal_session_limit_reached')
})

test('unavailable provider yields 501', async (t) => {
  const h = await terminalHub(t, { available: false })
  const res = await post(h.url, '/api/v1/terminal/sessions/create', { cwd: '/' }, h.tokens.alice)
  assert.equal(res.status, 501)
  assert.equal(res.body.error, 'terminal_pty_unavailable')
})

test('terminal.close terminates all active sessions', async (_t) => {
  const dbPath = tempDbPath()
  const provider = new FakePtyProvider()
  const terminal = new TerminalManager({ ptyProvider: provider })
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: dbPath + '.work' }),
  })
  const alice = hub.users.add('alice', { admin: true })
  const out = terminal.createSession({ user: { login: 'alice' }, cwd: '/' })
  assert.ok(!('error' in out))
  assert.equal(provider.procs.length, 1)
  await terminal.close()
  await hub.close()
  assert.equal(provider.procs[0].killed, true)
  assert.equal(terminal.listSessions().length, 0)
  void alice
})

test('diagnoseNodePtySpawnError reports missing spawn-helper execute permission on darwin', async () => {
  const { diagnoseNodePtySpawnError } = await import('../../src/adapters/terminal/node-pty.ts')
  const pkgRoot = mkdtempSync(join(tmpdir(), 'sa-pty-diag-'))
  try {
    const helperDir = join(pkgRoot, 'prebuilds', 'darwin-arm64')
    mkdirSync(helperDir, { recursive: true })
    const helperPath = join(helperDir, 'spawn-helper')
    writeFileSync(helperPath, 'helper')
    chmodSync(helperPath, 0o644)

    const orig = new Error('posix_spawnp failed.')
    const diagnosed = diagnoseNodePtySpawnError(orig, {
      platform: 'darwin',
      arch: 'arm64',
      packageRoot: pkgRoot,
    })
    assert.match(diagnosed.message, /spawn-helper is not executable/)
    assert.match(diagnosed.message, /chmod \+x/)
    assert.equal(diagnosed.cause, orig)

    chmodSync(helperPath, 0o755)
    assert.equal(
      diagnoseNodePtySpawnError(orig, {
        platform: 'darwin',
        arch: 'arm64',
        packageRoot: pkgRoot,
      }),
      orig,
    )

    const unrelated = new Error('ENOENT')
    assert.equal(
      diagnoseNodePtySpawnError(unrelated, {
        platform: 'darwin',
        arch: 'arm64',
        packageRoot: pkgRoot,
      }),
      unrelated,
    )
  } finally {
    rmSync(pkgRoot, { recursive: true, force: true })
  }
})

test(
  'real node-pty smoke test (skips when native module unavailable)',
  { timeout: 20_000 },
  async () => {
    const { loadNodePtyProvider } = await import('../../src/adapters/terminal/node-pty.ts')
    const provider = await loadNodePtyProvider()
    if (!provider.available) {
      console.log('node-pty unavailable on this host — skipping smoke test')
      return
    }
    const dir = join(tmpdir(), `sa-pty-smoke-${process.pid}`)
    mkdirSync(dir, { recursive: true })
    const shell = existsSync('/bin/sh') ? '/bin/sh' : process.env.SHELL || '/bin/zsh'
    const pty = provider.spawn({
      shell,
      args: [],
      cwd: dir,
      cols: 80,
      rows: 24,
      env: { ...(process.env as Record<string, string>), TERM: 'xterm-256color' },
    })
    let timer: ReturnType<typeof setTimeout> | undefined
    try {
      let output = ''
      const done = new Promise<void>((resolveDone) => {
        pty.onData((d) => {
          output += Buffer.from(d.buffer, d.byteOffset, d.byteLength).toString('utf8')
          if (output.includes('PTY_SMOKE_OK')) resolveDone()
        })
      })
      pty.write('echo PTY_SMOKE_OK\r')
      const timeout = new Promise<void>((_, reject) => {
        timer = setTimeout(() => reject(new Error('pty smoke timeout')), 10_000)
      })
      await Promise.race([done, timeout])
      assert.ok(output.includes('PTY_SMOKE_OK'))
    } finally {
      if (timer) clearTimeout(timer)
      pty.kill()
      rmSync(dir, { recursive: true, force: true })
    }
  },
)
