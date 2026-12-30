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

function runCli(args: string[], env: Record<string, string> = {}) {
  const child = spawn(process.execPath, ['--no-warnings', CLI, ...args], {
    env: {
      ...process.env,
      SA_CLIENT_CONFIG: join(tempDir('sa-gov-cli-'), 'client.json'),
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

const SAMPLE_CONVERSATION_ITEMS = [
  {
    id: 1,
    speaker: 'router',
    author: 'router',
    text: 'Prepared two governance proposals and applied one receipt.',
    at: Date.UTC(2026, 5, 1, 12, 0, 0),
    proposalCard: {
      proposalId: 'prop-1',
      domain: 'settings',
      action: 'update',
      riskLevel: 'L2',
      status: 'pending',
      summary: 'Enable strict review gate',
      sourceTicketId: 'T-10',
    },
    proposalCards: [
      {
        proposalId: 'prop-1',
        domain: 'settings',
        action: 'update',
        riskLevel: 'L2',
        status: 'pending',
        summary: 'Enable strict review gate',
        sourceTicketId: 'T-10',
      },
      {
        proposalId: 'prop-2',
        domain: 'roles',
        action: 'delete',
        riskLevel: 'L3',
        status: 'applied',
        summary: 'Remove legacy role',
      },
    ],
    actionReceipts: [
      {
        domain: 'projects',
        action: 'save',
        target: 'web-app',
        summary: 'Saved project web-app',
      },
    ],
    uiLinks: [
      {
        kind: 'open_file',
        label: 'config.yaml',
        payload: { path: '/tmp/config.yaml' },
      },
    ],
  },
  {
    id: 2,
    speaker: 'role',
    author: 'coder',
    ticketId: 'T-10',
    text: 'Need deployment target confirmation',
    at: Date.UTC(2026, 5, 1, 12, 1, 0),
    questionCard: {
      questionId: 'q-99',
      ticketId: 'T-10',
      role: 'coder',
      title: 'Deploy target',
      status: 'pending',
      questions: [
        {
          id: 'target',
          prompt: 'Which environments should we deploy?',
          multiSelect: true,
          options: [
            { key: 'staging', label: 'Staging', description: 'Safe pre-prod' },
            { key: 'prod', label: 'Production' },
          ],
        },
      ],
    },
  },
]

test('conversation renders proposal cards (deduped), question cards, receipts, and UI links in one-shot and --follow modes', async (t) => {
  let followCalls = 0
  const { url } = await startStubHub(t, (path, body, _req, res) => {
    res.setHeader('content-type', 'application/json')
    if (path === 'conversation') {
      if (body.waitMs) {
        followCalls++
        if (followCalls === 1) {
          res.end(JSON.stringify({ items: SAMPLE_CONVERSATION_ITEMS, cursor: 2 }))
          return
        }
        setTimeout(() => {
          if (!res.writableEnded) res.end(JSON.stringify({ items: [], cursor: 2 }))
        }, 400)
        return
      }
      res.end(JSON.stringify({ items: SAMPLE_CONVERSATION_ITEMS, cursor: 2 }))
      return
    }
    res.statusCode = 404
    res.end(JSON.stringify({ error: `unexpected ${path}` }))
  })

  const [oneShot, jsonMode, followMode] = await Promise.all([
    runCli(['conversation', '--hub', url, '--token', 'tok']),
    runCli(['conversation', '--json', '--hub', url, '--token', 'tok']),
    runCli(['conversation', '--follow', '--timeout', '0.3s', '--hub', url, '--token', 'tok']),
  ])

  assert.equal(oneShot.code, 0, oneShot.err)
  assert.match(oneShot.out, /\[proposal\] prop-1\s+pending\s+settings\.update/)
  assert.match(oneShot.out, /risk=L2/)
  assert.match(
    oneShot.out,
    /superagent proposal confirm prop-1 \| superagent proposal cancel prop-1/,
  )
  // prop-1 must not be rendered twice even when both proposalCard and proposalCards include it.
  assert.equal((oneShot.out.match(/\[proposal\] prop-1/g) ?? []).length, 1)
  assert.match(oneShot.out, /\[proposal\] prop-2\s+applied\s+roles\.delete/)
  assert.doesNotMatch(oneShot.out, /superagent proposal confirm prop-2/)
  assert.match(
    oneShot.out,
    /\[receipt\] projects\.save\s+target=web-app\s+summary=Saved project web-app/,
  )
  assert.match(oneShot.out, /\[link\] \[open_file\] config\.yaml \(\/tmp\/config\.yaml\)/)
  assert.match(oneShot.out, /\[question\] q-99\s+pending/)
  assert.match(oneShot.out, /\[target\] Which environments should we deploy\? \(multi-select\)/)
  assert.match(oneShot.out, /- staging: Staging — Safe pre-prod/)
  assert.match(oneShot.out, /next: superagent question answer q-99/)

  // --json preserves raw JSON items without human-readable card lines.
  assert.equal(jsonMode.code, 0, jsonMode.err)
  const parsed = JSON.parse(jsonMode.out)
  assert.equal(parsed.length, 2)
  assert.equal(parsed[0].proposalCards.length, 2)
  assert.equal(parsed[1].questionCard.questionId, 'q-99')

  // --follow renders the same structured cards before timing out (exit 4).
  assert.equal(followMode.code, 4, followMode.err)
  assert.match(followMode.out, /\[proposal\] prop-1\s+pending\s+settings\.update/)
  assert.match(followMode.out, /\[question\] q-99\s+pending/)
  assert.match(followMode.out, /\[receipt\] projects\.save/)
  assert.match(followMode.out, /\[link\] \[open_file\] config\.yaml/)
})

test('ask --wait and ticket messages --follow list blocking question and proposal IDs on person/waiting and exit 0', async (t) => {
  const { url } = await startStubHub(t, (path, body, _req, res) => {
    res.setHeader('content-type', 'application/json')
    if (path === 'ask') {
      res.end(
        JSON.stringify({
          disposition: 'queued',
          triggerId: 'trig-1',
          ticketId: 'T-wait-1',
          cursor: 0,
          activityCursor: 0,
        }),
      )
      return
    }
    if (path === 'messages') {
      res.end(JSON.stringify({ messages: [], inputs: [], activity: [] }))
      return
    }
    if (path === 'updates') {
      res.end(
        JSON.stringify({
          ticketId: 'T-wait-1',
          phase: 'person/waiting',
          settled: true,
          messages: [],
          activity: [],
          cursor: 1,
          activityCursor: 1,
        }),
      )
      return
    }
    if (path === 'questions') {
      assert.equal(body.status, 'pending')
      assert.equal(body.ticketId, 'T-wait-1')
      res.end(
        JSON.stringify({
          questions: [
            {
              questionId: 'q-wait-7',
              ticketId: 'T-wait-1',
              role: 'coder',
              title: 'Clarify API schema',
              status: 'pending',
              questions: [{ id: 'q1', prompt: 'Use v2?' }],
            },
          ],
        }),
      )
      return
    }
    if (path === 'proposals') {
      assert.equal(body.status, 'pending')
      res.end(
        JSON.stringify({
          proposals: [
            {
              proposalId: 'prop-wait-3',
              domain: 'integrations',
              action: 'enable',
              riskLevel: 'L2',
              status: 'pending',
              summary: 'Enable GitHub webhook',
              sourceTicketId: 'T-wait-1',
            },
            {
              proposalId: 'prop-other-ticket',
              domain: 'settings',
              action: 'update',
              riskLevel: 'L2',
              status: 'pending',
              summary: 'Unrelated ticket proposal',
              sourceTicketId: 'T-other',
            },
          ],
        }),
      )
      return
    }
    res.statusCode = 404
    res.end(JSON.stringify({ error: `unexpected ${path}` }))
  })

  const [askWait, followMsgs] = await Promise.all([
    runCli(['ask', 'deploy app', '--wait', '--hub', url, '--token', 'tok']),
    runCli(['ticket', 'messages', 'T-wait-1', '--follow', '--hub', url, '--token', 'tok']),
  ])

  for (const res of [askWait, followMsgs]) {
    assert.equal(res.code, 0, res.err)
    assert.match(res.out, /T-wait-1\s+person\/waiting/)
    assert.match(res.out, /waiting on question q-wait-7/)
    assert.match(res.out, /next: superagent question answer q-wait-7/)
    assert.match(res.out, /waiting on proposal prop-wait-3\s+integrations\.enable/)
    assert.match(
      res.out,
      /next: superagent proposal confirm prop-wait-3 \| superagent proposal cancel prop-wait-3/,
    )
    assert.doesNotMatch(res.out, /prop-other-ticket/)
  }
})
