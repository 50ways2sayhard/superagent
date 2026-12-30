import { test } from 'node:test'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import {
  createServer as createHttpServer,
  type IncomingMessage,
  type ServerResponse,
} from 'node:http'
import type { AddressInfo, Socket } from 'node:net'
import { join, resolve } from 'node:path'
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
      SA_CLIENT_CONFIG: join(tempDir('sa-plan-act-cli-'), 'client.json'),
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
  }>((resolveDone) => {
    child.on('close', (code, signal) => resolveDone({ code, signal, out, err }))
  })
  return { child, done }
}

function sa(args: string[], env: Record<string, string> = {}) {
  return spawnCli(args, env).done
}

test('plan activity supports one-shot, --after, --json, --follow streaming, --timeout (exit 4), and SIGINT (exit 130)', async (t) => {
  const now = Date.UTC(2026, 5, 1, 12, 0, 0)
  const events = [
    { id: 1, planId: 12, turnId: 't1', kind: 'thinking', text: 'reading files', at: now },
    { id: 2, planId: 12, turnId: 't1', kind: 'tool', text: 'edit plan steps', at: now + 1000 },
  ]
  const seenAfter: number[] = []
  let pollCount = 0
  let sigintReady!: () => void
  const sigintInFlight = new Promise<void>((r) => {
    sigintReady = r
  })

  const stub = await startStubHub(t, (path, body, _req, res) => {
    res.setHeader('content-type', 'application/json')
    if (path === 'plans/activity') {
      const after = Number(body.after ?? 0)
      seenAfter.push(after)
      pollCount++
      if (body.planId === 'sigint-plan') {
        res.end(JSON.stringify({ items: [] }))
        sigintReady()
        return
      }
      res.end(JSON.stringify({ items: events.filter((e) => e.id > after) }))
      return
    }
    res.statusCode = 404
    res.end(JSON.stringify({ error: `unexpected ${path}` }))
  })

  const [oneShot, oneShotAfterJson, followNdjson] = await Promise.all([
    sa(['plan', 'activity', '12', '--hub', stub.url, '--token', 'tok']),
    sa(['plan', 'activity', '12', '--after', '1', '--json', '--hub', stub.url, '--token', 'tok']),
    sa([
      'plan',
      'activity',
      '12',
      '--follow',
      '--timeout',
      '0.35s',
      '--json',
      '--hub',
      stub.url,
      '--token',
      'tok',
    ]),
  ])

  assert.equal(oneShot.code, 0, oneShot.err)
  assert.match(oneShot.out, /plan:12\s+\[thinking\] reading files/)
  assert.match(oneShot.out, /plan:12\s+\[tool\] edit plan steps/)

  assert.equal(oneShotAfterJson.code, 0, oneShotAfterJson.err)
  const parsedOneShot = JSON.parse(oneShotAfterJson.out) as { id: number }[]
  assert.deepEqual(
    parsedOneShot.map((e) => e.id),
    [2],
  )

  assert.equal(followNdjson.code, 4, followNdjson.err)
  assert.match(followNdjson.err, /resume with: superagent plan activity 12 --follow --after 2/)
  const ndjsonLines = followNdjson.out
    .trim()
    .split('\n')
    .map((l) => JSON.parse(l) as { id: number })
  assert.deepEqual(
    ndjsonLines.map((e) => e.id),
    [1, 2],
  )
  assert.ok(pollCount >= 2)
  assert.ok(seenAfter.includes(2))

  // SIGINT cancels plan activity --follow with exit 130.
  const spawned = spawnCli([
    'plan',
    'activity',
    'sigint-plan',
    '--follow',
    '--hub',
    stub.url,
    '--token',
    'tok',
  ])
  await sigintInFlight
  spawned.child.kill('SIGINT')
  const sigRes = await spawned.done
  assert.equal(sigRes.code, 130, sigRes.err)
  assert.match(sigRes.err, /Detached from plan sigint-plan activity/)
})
