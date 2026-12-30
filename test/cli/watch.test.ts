import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import {
  createServer as createHttpServer,
  type IncomingMessage,
  type ServerResponse,
} from 'node:http'
import { createServer as createNetServer, type AddressInfo, type Socket } from 'node:net'
import { join, resolve } from 'node:path'
import { ApiError, Client, HubUnreachable, RequestAborted } from '../../clients/cli/client.ts'
import { runWatchLoop } from '../../clients/cli/watch.ts'
import { tempDir } from '../support/tmp.ts'

const CLI = resolve(import.meta.dirname, '../../clients/cli/main.ts')

function readJsonBody(req: IncomingMessage): Promise<any> {
  return new Promise((resolveBody, reject) => {
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8')
      resolveBody(raw ? JSON.parse(raw) : {})
    })
    req.on('error', reject)
  })
}

async function startStubHub(
  t: test.TestContext,
  handler: (
    path: string,
    body: any,
    req: IncomingMessage,
    res: ServerResponse,
  ) => void | Promise<void>,
): Promise<{ url: string }> {
  const openSockets = new Set<Socket>()
  const server = createHttpServer(async (req, res) => {
    const urlPath = (req.url ?? '').replace(/^\/api\/v1\//, '')
    let body: any = {}
    try {
      body = await readJsonBody(req)
    } catch {
      return
    }
    try {
      await handler(urlPath, body, req, res)
    } catch {
      if (!res.writableEnded) {
        res.statusCode = 500
        res.end(JSON.stringify({ error: 'stub handler error' }))
      }
    }
  })
  server.on('connection', (sock) => {
    openSockets.add(sock)
    sock.on('close', () => openSockets.delete(sock))
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', () => r()))
  t.after(async () => {
    for (const sock of openSockets) sock.destroy()
    await new Promise<void>((r) => server.close(() => r()))
  })
  const port = (server.address() as AddressInfo).port
  return { url: `http://127.0.0.1:${port}` }
}

function spawnCli(args: string[], env: Record<string, string> = {}) {
  const child = spawn(process.execPath, ['--no-warnings', CLI, ...args], {
    env: {
      ...process.env,
      SA_CLIENT_CONFIG: join(tempDir('sa-watch-cfg-'), 'client.json'),
      ...env,
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  })
  let out = ''
  let err = ''
  child.stdout.on('data', (d) => {
    out += String(d)
  })
  child.stderr.on('data', (d) => {
    err += String(d)
  })
  const done = new Promise<{
    code: number | null
    signal: NodeJS.Signals | null
    out: string
    err: string
  }>((r) => {
    child.on('close', (code, signal) => r({ code, signal, out, err }))
  })
  return { child, done }
}

test('Client.call times out on a stalled TCP socket with HubUnreachable', async (t) => {
  const sockets = new Set<Socket>()
  const netServer = createNetServer((sock) => {
    sockets.add(sock)
    sock.on('close', () => sockets.delete(sock))
    // Accept TCP connection and never reply.
  })
  await new Promise<void>((r) => netServer.listen(0, '127.0.0.1', () => r()))
  t.after(async () => {
    for (const s of sockets) s.destroy()
    await new Promise<void>((r) => netServer.close(() => r()))
  })
  const port = (netServer.address() as AddressInfo).port
  const url = `http://127.0.0.1:${port}`

  const client = new Client({ hub: url, token: 'tok' })
  const t0 = Date.now()
  await assert.rejects(
    () => client.call('status', {}, { timeoutMs: 120 }),
    (err: unknown) => err instanceof HubUnreachable && /timed out/i.test(err.message),
  )
  assert.ok(Date.now() - t0 < 1_000, 'timeout should fire promptly')

  // CLI subprocess also exits 2 with a clear timeout message.
  const { done } = spawnCli(['status'], { SA_HUB: url, SA_TOKEN: 'tok', SA_RPC_TIMEOUT_MS: '150' })
  const res = await done
  assert.equal(res.code, 2, res.err)
  assert.match(res.err, /cannot reach the hub/i)
  assert.match(res.err, /timed out/i)
})

test('Client.call distinguishes caller AbortSignal from timeout, honors waitMs grace, and never retries mutating calls', async (t) => {
  let askCalls = 0
  const stub = await startStubHub(t, async (path, _body, _req, res) => {
    if (path === 'slow') {
      await new Promise((r) => setTimeout(r, 250))
      if (!res.writableEnded) {
        res.setHeader('content-type', 'application/json')
        res.end(JSON.stringify({ ok: true }))
      }
      return
    }
    if (path === 'ask') {
      askCalls++
      res.statusCode = 503
      res.setHeader('content-type', 'application/json')
      res.end(JSON.stringify({ error: 'temporarily unavailable' }))
      return
    }
    res.statusCode = 404
    res.end(JSON.stringify({ error: 'not found' }))
  })

  const client = new Client({ hub: stub.url, token: 'tok' }, { defaultTimeoutMs: 100 })

  // Caller abort throws RequestAborted (not HubUnreachable).
  const ac = new AbortController()
  setTimeout(() => ac.abort(), 30)
  await assert.rejects(
    () => client.call('slow', {}, { signal: ac.signal, timeoutMs: 5_000 }),
    (err: unknown) => err instanceof RequestAborted,
  )

  // Long-poll body with waitMs gets waitMs + grace buffer (succeeds even though defaultTimeoutMs is 100ms).
  const longPoll = await client.call<{ ok: boolean }>('slow', { waitMs: 300 })
  assert.equal(longPoll.ok, true)

  // Mutating RPC `ask` is NOT retried on 503 inside Client.call.
  await assert.rejects(
    () => client.call('ask', { text: 'hello' }),
    (err: unknown) => err instanceof ApiError && err.status === 503,
  )
  assert.equal(askCalls, 1)
})

test('SIGINT cancels messages --follow, ask --wait, conversation --follow, and plugin auth --wait in under 200ms with exit 130', async (t) => {
  const cases: Array<{
    name: string
    args: string[]
    triggerPath: string
    expectedStderr: RegExp
  }> = [
    {
      name: 'messages --follow',
      args: ['messages', 'T-12345678', '--follow'],
      triggerPath: 'updates',
      expectedStderr: /Detached from T-12345678/,
    },
    {
      name: 'ask --wait',
      args: ['ask', 'long running task', '--wait'],
      triggerPath: 'updates',
      expectedStderr: /Detached — T-12345678/,
    },
    {
      name: 'conversation --follow',
      args: ['conversation', '--follow'],
      triggerPath: 'conversation',
      expectedStderr: /Detached from conversation/,
    },
    {
      name: 'plugin auth --wait',
      args: ['plugin', 'auth', 'demo-int', '--wait'],
      triggerPath: 'integrations/auth/poll',
      expectedStderr:
        /Detached from authorization of "demo-int"\. Resume with: superagent plugin auth demo-int --session sess-1 --wait/,
    },
  ]

  for (const c of cases) {
    let signalReady!: () => void
    const inFlight = new Promise<void>((r) => {
      signalReady = r
    })
    const stub = await startStubHub(t, (path, _body, _req, res) => {
      res.setHeader('content-type', 'application/json')
      if (path === 'messages') {
        res.end(JSON.stringify({ messages: [] }))
        return
      }
      if (path === 'ask') {
        res.end(
          JSON.stringify({
            disposition: 'admitted',
            triggerId: 'TR-1',
            ticketId: 'T-12345678',
            cursor: 0,
          }),
        )
        return
      }
      if (path === 'integrations/auth/begin') {
        res.end(
          JSON.stringify({
            ok: true,
            integrationId: 'demo-int',
            sessionId: 'sess-1',
            mode: 'device_code',
            verificationUrl: 'https://example.com/device',
            userCode: 'ABCD-1234',
            intervalSec: 30,
          }),
        )
        return
      }
      if (path === 'integrations/auth/poll') {
        // Return pending immediately; CLI will enter the 30s abortable poll sleep.
        res.end(
          JSON.stringify({
            ok: true,
            integrationId: 'demo-int',
            sessionId: 'sess-1',
            status: 'pending',
            intervalSec: 30,
          }),
        )
        setTimeout(() => signalReady(), 25)
        return
      }
      if (path === c.triggerPath) {
        // Hold the 20s long-poll open without responding.
        signalReady()
        return
      }
      res.statusCode = 404
      res.end(JSON.stringify({ error: `unexpected path ${path}` }))
    })

    const { child, done } = spawnCli(c.args, { SA_HUB: stub.url, SA_TOKEN: 'tok' })
    await inFlight
    const t0 = Date.now()
    child.kill('SIGINT')
    const res = await done
    const elapsedMs = Date.now() - t0

    assert.equal(
      res.code,
      130,
      `${c.name}: expected exit 130, got ${res.code} (stderr: ${res.err})`,
    )
    assert.ok(elapsedMs < 200, `${c.name}: expected SIGINT exit < 200ms, took ${elapsedMs}ms`)
    assert.match(res.err, c.expectedStderr, `${c.name}: missing detached notice on stderr`)
  }
})

test('conversation --follow --timeout exits 4 with resume hint and --help advertises --timeout', async (t) => {
  const help = await spawnCli(['conversation', '--help']).done
  assert.equal(help.code, 0)
  assert.match(help.out, /--timeout/)

  const stub = await startStubHub(t, async (path, body, _req, res) => {
    assert.equal(path, 'conversation')
    const waitMs = Math.min(200, Number(body.waitMs ?? 0))
    await new Promise((r) => setTimeout(r, waitMs))
    res.setHeader('content-type', 'application/json')
    res.end(JSON.stringify({ items: [], cursor: body.after ?? 0 }))
  })

  const res = await spawnCli(['conversation', '--follow', '--timeout', '0.3s'], {
    SA_HUB: stub.url,
    SA_TOKEN: 'tok',
  }).done

  assert.equal(res.code, 4, res.err)
  assert.match(res.err, /resume with: superagent conversation --follow/)
})

test('watch loops recover from transient 503 and HubUnreachable without corrupting --json stdout', async (t) => {
  // 1. messages --follow --json
  let msgPoll = 0
  const seenAfter: number[] = []
  const msgStub = await startStubHub(t, (path, body, req, res) => {
    if (path === 'messages') {
      res.setHeader('content-type', 'application/json')
      res.end(JSON.stringify({ messages: [] }))
      return
    }
    if (path === 'updates') {
      msgPoll++
      seenAfter.push(body.after)
      if (msgPoll === 1) {
        res.setHeader('content-type', 'application/json')
        res.end(
          JSON.stringify({
            ticketId: 'T-1',
            phase: 'working',
            settled: false,
            cursor: 1,
            messages: [{ id: 1, body: 'first chunk', at: Date.now() }],
          }),
        )
        return
      }
      if (msgPoll === 2) {
        res.statusCode = 503
        res.setHeader('content-type', 'application/json')
        res.end(JSON.stringify({ error: 'hub restarting' }))
        return
      }
      if (msgPoll === 3) {
        req.socket.destroy()
        return
      }
      res.setHeader('content-type', 'application/json')
      res.end(
        JSON.stringify({
          ticketId: 'T-1',
          phase: 'ended',
          settled: true,
          cursor: 2,
          messages: [{ id: 2, body: 'second chunk', at: Date.now() }],
        }),
      )
    }
  })

  const msgRes = await spawnCli(['messages', 'T-1', '--follow', '--json'], {
    SA_HUB: msgStub.url,
    SA_TOKEN: 'tok',
  }).done
  assert.equal(msgRes.code, 0, msgRes.err)
  assert.match(msgRes.err, /reconnecting/i)
  const msgLines = msgRes.out
    .trim()
    .split('\n')
    .map((l) => JSON.parse(l) as { id: number; body: string })
  assert.deepEqual(
    msgLines.map((m) => m.id),
    [1, 2],
  )
  // After cursor=1 was received on poll 1, retries on polls 2, 3, 4 all resumed from cursor=1.
  assert.deepEqual(seenAfter, [0, 1, 1, 1])

  // 2. conversation --follow --json with transient 503 and timeout expiry
  let convPoll = 0
  const convAfter: number[] = []
  const convStub = await startStubHub(t, async (path, body, _req, res) => {
    assert.equal(path, 'conversation')
    convPoll++
    convAfter.push(body.after)
    if (convPoll === 1) {
      res.setHeader('content-type', 'application/json')
      res.end(
        JSON.stringify({
          cursor: 10,
          items: [{ id: 10, speaker: 'user', author: 'alice', text: 'hello', at: Date.now() }],
        }),
      )
      return
    }
    if (convPoll === 2) {
      res.statusCode = 503
      res.setHeader('content-type', 'application/json')
      res.end(JSON.stringify({ error: 'temporary overload' }))
      return
    }
    if (convPoll === 3) {
      res.setHeader('content-type', 'application/json')
      res.end(
        JSON.stringify({
          cursor: 11,
          items: [{ id: 11, speaker: 'agent', author: 'router', text: 'hi back', at: Date.now() }],
        }),
      )
      return
    }
    await new Promise((r) => setTimeout(r, Math.min(200, Number(body.waitMs ?? 0))))
    res.setHeader('content-type', 'application/json')
    res.end(JSON.stringify({ cursor: 11, items: [] }))
  })

  const convRes = await spawnCli(['conversation', '--follow', '--timeout', '1s', '--json'], {
    SA_HUB: convStub.url,
    SA_TOKEN: 'tok',
  }).done
  assert.equal(convRes.code, 4, convRes.err)
  assert.match(convRes.err, /reconnecting/i)
  const convLines = convRes.out
    .trim()
    .split('\n')
    .map((l) => JSON.parse(l) as { id?: number; text?: string; ok?: boolean; status?: string })
  assert.deepEqual(
    convLines.slice(0, 2).map((i) => i.id),
    [10, 11],
  )
  assert.equal(convLines[2]?.ok, false)
  assert.equal(convLines[2]?.status, 'timeout')
  assert.equal(convAfter[0], 0)
  assert.equal(convAfter[1], 10)
  assert.equal(convAfter[2], 10)

  // 3. plugin auth --wait --json recovers from 503 and socket drop
  let authPoll = 0
  const authStub = await startStubHub(t, (path, _body, req, res) => {
    if (path === 'integrations/auth/begin') {
      res.setHeader('content-type', 'application/json')
      res.end(
        JSON.stringify({
          ok: true,
          integrationId: 'demo',
          sessionId: 's1',
          mode: 'device_code',
          verificationUrl: 'https://example.com',
          userCode: '1234',
          intervalSec: 0.5,
        }),
      )
      return
    }
    if (path === 'integrations/auth/poll') {
      authPoll++
      if (authPoll === 1) {
        res.statusCode = 503
        res.setHeader('content-type', 'application/json')
        res.end(JSON.stringify({ error: 'busy' }))
        return
      }
      if (authPoll === 2) {
        req.socket.destroy()
        return
      }
      res.setHeader('content-type', 'application/json')
      res.end(
        JSON.stringify({
          ok: true,
          integrationId: 'demo',
          sessionId: 's1',
          status: 'completed',
          message: 'done',
        }),
      )
    }
  })

  const authRes = await spawnCli(['plugin', 'auth', 'demo', '--wait', '--json'], {
    SA_HUB: authStub.url,
    SA_TOKEN: 'tok',
  }).done
  assert.equal(authRes.code, 0, authRes.err)
  assert.match(authRes.err, /reconnecting/i)
  const authJson = JSON.parse(authRes.out) as { status: string }
  assert.equal(authJson.status, 'completed')
})

test('runWatchLoop removes signal listeners in finally and does not retry 4xx ApiError', async () => {
  const sigintBefore = process.listenerCount('SIGINT')
  const sigtermBefore = process.listenerCount('SIGTERM')

  let attempts = 0
  const errLogs: string[] = []
  const code = await runWatchLoop({
    timeoutMs: 2_000,
    initialBackoffMs: 10,
    maxBackoffMs: 40,
    logErr: (m) => errLogs.push(m),
    step: async () => {
      attempts++
      if (attempts === 1) throw new HubUnreachable('hub down')
      if (attempts === 2) throw new ApiError(502, 'bad gateway')
      return { done: true, exitCode: 0 }
    },
  })
  assert.equal(code, 0)
  assert.equal(attempts, 3)
  assert.equal(errLogs.length, 2)
  assert.equal(process.listenerCount('SIGINT'), sigintBefore)
  assert.equal(process.listenerCount('SIGTERM'), sigtermBefore)

  // 4xx ApiError is not retried and still cleans up signal listeners.
  let fourXxAttempts = 0
  await assert.rejects(
    () =>
      runWatchLoop({
        timeoutMs: 2_000,
        initialBackoffMs: 10,
        step: async () => {
          fourXxAttempts++
          throw new ApiError(404, 'not found')
        },
      }),
    (err: unknown) => err instanceof ApiError && err.status === 404,
  )
  assert.equal(fourXxAttempts, 1)
  assert.equal(process.listenerCount('SIGINT'), sigintBefore)
  assert.equal(process.listenerCount('SIGTERM'), sigtermBefore)
})

test('ask, ticket reply, and ticket reopen with --wait --json accumulate and deduplicate messages across multiple polls', async (t) => {
  const cases: Array<{ name: string; args: string[]; initialPath: string }> = [
    { name: 'ask', args: ['ask', 'do multi-step work', '--wait', '--json'], initialPath: 'ask' },
    {
      name: 'ticket reply',
      args: ['ticket', 'reply', 'T-100', 'continue', '--wait', '--json'],
      initialPath: 'reply',
    },
    {
      name: 'ticket reopen',
      args: ['ticket', 'reopen', 'T-100', 'one more thing', '--wait', '--json'],
      initialPath: 'reopen',
    },
  ]

  for (const c of cases) {
    let pollCount = 0
    const seenAfter: number[] = []
    const stub = await startStubHub(t, (path, body, _req, res) => {
      res.setHeader('content-type', 'application/json')
      if (path === c.initialPath) {
        res.end(
          JSON.stringify({
            disposition: 'admitted',
            triggerId: 'TR-100',
            ticketId: 'T-100',
            cursor: 0,
          }),
        )
        return
      }
      if (path === 'updates') {
        pollCount++
        seenAfter.push(body.after)
        if (pollCount === 1) {
          res.end(
            JSON.stringify({
              ticketId: 'T-100',
              phase: 'working',
              settled: false,
              cursor: 1,
              messages: [{ id: 1, body: 'step 1', at: 1000 }],
            }),
          )
          return
        }
        if (pollCount === 2) {
          // Include a duplicate of id=1 plus a new message id=2 to verify deduplication.
          res.end(
            JSON.stringify({
              ticketId: 'T-100',
              phase: 'working',
              settled: false,
              cursor: 2,
              messages: [
                { id: 1, body: 'step 1', at: 1000 },
                { id: 2, body: 'step 2', at: 2000 },
              ],
            }),
          )
          return
        }
        res.end(
          JSON.stringify({
            ticketId: 'T-100',
            phase: 'ended',
            settled: true,
            cursor: 3,
            messages: [{ id: 3, body: 'final answer', at: 3000 }],
          }),
        )
        return
      }
      res.statusCode = 404
      res.end(JSON.stringify({ error: `unexpected path ${path}` }))
    })

    const res = await spawnCli(c.args, { SA_HUB: stub.url, SA_TOKEN: 'tok' }).done
    assert.equal(res.code, 0, `${c.name}: ${res.err}`)
    const parsed = JSON.parse(res.out) as {
      ticketId: string
      phase: string
      settled: boolean
      messages: { id: number; body: string }[]
    }
    assert.equal(parsed.ticketId, 'T-100')
    assert.equal(parsed.phase, 'ended')
    assert.equal(parsed.settled, true)
    assert.deepEqual(
      parsed.messages.map((m) => ({ id: m.id, body: m.body })),
      [
        { id: 1, body: 'step 1' },
        { id: 2, body: 'step 2' },
        { id: 3, body: 'final answer' },
      ],
      `${c.name}: expected all accumulated messages in order`,
    )
    assert.deepEqual(seenAfter, [0, 1, 2])
  }
})

test('watch commands in --json mode emit structured JSON on timeout (exit 4) and SIGINT (exit 130)', async (t) => {
  // 1. Timeout cases: ask --wait --json, ticket messages --follow --json, conversation --follow --json
  const timeoutCases: Array<{ name: string; args: string[]; expectedStatus: string }> = [
    {
      name: 'ask --wait --json timeout',
      args: ['ask', 'slow task', '--wait', '--timeout', '0.25s', '--json'],
      expectedStatus: 'timeout',
    },
    {
      name: 'ticket messages --follow --json timeout',
      args: ['ticket', 'messages', 'T-9', '--follow', '--timeout', '0.25s', '--json'],
      expectedStatus: 'timeout',
    },
    {
      name: 'conversation --follow --json timeout',
      args: ['conversation', '--follow', '--timeout', '0.25s', '--json'],
      expectedStatus: 'timeout',
    },
  ]

  for (const c of timeoutCases) {
    let askPoll = 0
    const stub = await startStubHub(t, async (path, body, _req, res) => {
      res.setHeader('content-type', 'application/json')
      if (path === 'ask') {
        res.end(
          JSON.stringify({
            disposition: 'admitted',
            triggerId: 'TR-9',
            ticketId: 'T-9',
            cursor: 0,
          }),
        )
        return
      }
      if (path === 'messages') {
        res.end(JSON.stringify({ messages: [] }))
        return
      }
      if (path === 'updates') {
        askPoll++
        if (askPoll === 1 && c.args[0] === 'ask') {
          res.end(
            JSON.stringify({
              ticketId: 'T-9',
              phase: 'working',
              settled: false,
              cursor: 1,
              messages: [{ id: 1, body: 'partial progress', at: 1000 }],
            }),
          )
          return
        }
        await new Promise((r) => setTimeout(r, Math.min(150, Number(body.waitMs ?? 0))))
        res.end(
          JSON.stringify({
            ticketId: 'T-9',
            phase: 'working',
            settled: false,
            cursor: body.after ?? 0,
            messages: [],
          }),
        )
        return
      }
      if (path === 'conversation') {
        await new Promise((r) => setTimeout(r, Math.min(150, Number(body.waitMs ?? 0))))
        res.end(JSON.stringify({ cursor: body.after ?? 0, items: [] }))
        return
      }
      res.statusCode = 404
      res.end(JSON.stringify({ error: `unexpected path ${path}` }))
    })

    const res = await spawnCli(c.args, { SA_HUB: stub.url, SA_TOKEN: 'tok' }).done
    assert.equal(res.code, 4, `${c.name}: expected exit 4, got ${res.code} (err: ${res.err})`)
    const payload = JSON.parse(res.out.trim()) as {
      ok: boolean
      status: string
      error: string
      messages?: { id: number; body: string }[]
    }
    assert.equal(payload.ok, false)
    assert.equal(payload.status, c.expectedStatus)
    assert.match(payload.error, /timed out/i)
    if (c.args[0] === 'ask') {
      assert.deepEqual(
        payload.messages?.map((m) => m.id),
        [1],
      )
    }
  }

  // 2. SIGINT cases in --json mode
  const sigintCases: Array<{ name: string; args: string[]; triggerPath: string }> = [
    {
      name: 'ask --wait --json SIGINT',
      args: ['ask', 'long task', '--wait', '--json'],
      triggerPath: 'updates',
    },
    {
      name: 'ticket messages --follow --json SIGINT',
      args: ['ticket', 'messages', 'T-9', '--follow', '--json'],
      triggerPath: 'updates',
    },
    {
      name: 'conversation --follow --json SIGINT',
      args: ['conversation', '--follow', '--json'],
      triggerPath: 'conversation',
    },
  ]

  for (const c of sigintCases) {
    let signalReady!: () => void
    const inFlight = new Promise<void>((r) => {
      signalReady = r
    })
    const stub = await startStubHub(t, (path, _body, _req, res) => {
      res.setHeader('content-type', 'application/json')
      if (path === 'ask') {
        res.end(
          JSON.stringify({
            disposition: 'admitted',
            triggerId: 'TR-9',
            ticketId: 'T-9',
            cursor: 0,
          }),
        )
        return
      }
      if (path === 'messages') {
        res.end(JSON.stringify({ messages: [] }))
        return
      }
      if (path === c.triggerPath) {
        signalReady()
        return
      }
      res.statusCode = 404
      res.end(JSON.stringify({ error: `unexpected path ${path}` }))
    })

    const { child, done } = spawnCli(c.args, { SA_HUB: stub.url, SA_TOKEN: 'tok' })
    await inFlight
    child.kill('SIGINT')
    const res = await done
    assert.equal(res.code, 130, `${c.name}: expected exit 130, got ${res.code} (err: ${res.err})`)
    const payload = JSON.parse(res.out.trim()) as { ok: boolean; status: string; error: string }
    assert.equal(payload.ok, false)
    assert.equal(payload.status, 'interrupted')
    assert.match(payload.error, /interrupted/i)
  }
})
