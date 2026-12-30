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

function sa(args: string[], env: Record<string, string> = {}) {
  const child = spawn(process.execPath, ['--no-warnings', CLI, ...args], {
    env: {
      ...process.env,
      SA_CLIENT_CONFIG: join(tempDir('sa-ask-plan-cli-'), 'client.json'),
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
  return new Promise<{
    code: number | null
    signal: NodeJS.Signals | null
    out: string
    err: string
  }>((resolveDone) => {
    child.on('close', (code, signal) => resolveDone({ code, signal, out, err }))
  })
}

test('ask --plan --wait and ask --to plan:<id> --wait handle startup window, stream activity, and print reply', async (t) => {
  const now = Date.UTC(2026, 5, 1, 12, 0, 0)
  const makeStub = async () => {
    let sent = false
    let detailPolls = 0
    return startStubHub(t, (path, body, _req, res) => {
      res.setHeader('content-type', 'application/json')
      if (path === 'plans/message' || path === 'instruct') {
        sent = true
        res.end(
          JSON.stringify({
            ok: true,
            planId: 12,
            sessionId: 'plan_sess_12',
            messageId: 100,
            routedTo: 'plan_session',
          }),
        )
        return
      }
      if (path === 'plans/activity') {
        if (!sent) {
          // Pre-turn historical activity that should be skipped by initial cursor.
          res.end(
            JSON.stringify({
              items: [
                { id: 5, planId: 12, turnId: 'old', kind: 'tool', text: 'old event', at: now },
              ],
            }),
          )
          return
        }
        const after = Number(body.after ?? 0)
        const allNew =
          detailPolls >= 1
            ? [
                {
                  id: 6,
                  planId: 12,
                  turnId: 't1',
                  kind: 'tool',
                  text: 'updating step S2',
                  at: now + 1000,
                },
              ]
            : []
        res.end(JSON.stringify({ items: allNew.filter((a) => a.id > after) }))
        return
      }
      if (path === 'plans/detail') {
        detailPolls++
        // Poll 1 simulates startup window (sessionActive still false before turn begins),
        // Poll 2 is active, Poll 3 settles to idle after reply is emitted.
        const sessionActive = detailPolls === 2
        res.end(JSON.stringify({ plan: { id: 12, slug: 'auth-plan', sessionActive } }))
        return
      }
      if (path === 'conversation') {
        assert.equal(body.to, 'plan:12')
        const after = Number(body.after ?? 0)
        const replies =
          detailPolls >= 2
            ? [
                {
                  id: 101,
                  speaker: 'role',
                  author: 'architect',
                  text: 'Split step S2 into S2a and S2b.',
                  at: now + 2000,
                },
              ]
            : []
        const items = replies.filter((m) => m.id > after)
        res.end(JSON.stringify({ items, cursor: items.at(-1)?.id ?? after }))
        return
      }
      res.statusCode = 404
      res.end(JSON.stringify({ error: `unexpected ${path}` }))
    })
  }

  const [stub1, stub2, stub3] = await Promise.all([makeStub(), makeStub(), makeStub()])
  const [byPlan, byTo, byPlanJson] = await Promise.all([
    sa(['ask', 'split step S2', '--plan', '12', '--wait', '--hub', stub1.url, '--token', 'tok']),
    sa(['ask', 'split step S2', '--to', 'plan:12', '--wait', '--hub', stub2.url, '--token', 'tok']),
    sa([
      'ask',
      'split step S2',
      '--plan',
      '12',
      '--wait',
      '--json',
      '--hub',
      stub3.url,
      '--token',
      'tok',
    ]),
  ])

  for (const res of [byPlan, byTo]) {
    assert.equal(res.code, 0, res.err)
    assert.match(res.out, /plan:12\s+sent/)
    assert.match(res.out, /\[tool\] updating step S2/)
    assert.doesNotMatch(res.out, /old event/)
    assert.match(res.out, /architect: Split step S2 into S2a and S2b\./)
  }

  assert.equal(byPlanJson.code, 0, byPlanJson.err)
  const payload = JSON.parse(byPlanJson.out) as {
    ok: boolean
    planId: number
    messages: { id: number; text: string }[]
    activity: { id: number; text: string }[]
    sessionActive: boolean
  }
  assert.equal(payload.ok, true)
  assert.equal(payload.planId, 12)
  assert.equal(payload.sessionActive, false)
  assert.equal(payload.messages.length, 1)
  assert.equal(payload.messages[0].text, 'Split step S2 into S2a and S2b.')
  assert.equal(payload.activity.length, 1)
  assert.equal(payload.activity[0].id, 6)
})

test('ask --plan --wait --timeout exits 4 with plan activity --follow resume hint', async (t) => {
  const stub = await startStubHub(t, (path, body, _req, res) => {
    res.setHeader('content-type', 'application/json')
    if (path === 'plans/message') {
      res.end(
        JSON.stringify({
          ok: true,
          planId: 12,
          sessionId: 'plan_sess_12',
          messageId: 100,
          routedTo: 'plan_session',
        }),
      )
      return
    }
    if (path === 'plans/activity') {
      res.end(JSON.stringify({ items: [] }))
      return
    }
    if (path === 'plans/detail') {
      res.end(JSON.stringify({ plan: { id: 12, slug: 'auth-plan', sessionActive: true } }))
      return
    }
    if (path === 'conversation') {
      const waitMs = Math.min(150, Number(body.waitMs ?? 0))
      setTimeout(() => {
        if (!res.writableEnded) {
          res.end(JSON.stringify({ items: [], cursor: Number(body.after ?? 0) }))
        }
      }, waitMs)
      return
    }
    res.statusCode = 404
    res.end(JSON.stringify({ error: `unexpected ${path}` }))
  })

  const res = await sa([
    'ask',
    'still thinking',
    '--plan',
    '12',
    '--wait',
    '--timeout',
    '0.3s',
    '--hub',
    stub.url,
    '--token',
    'tok',
  ])
  assert.equal(res.code, 4, res.err)
  assert.match(res.err, /superagent plan activity 12 --follow/)
})
