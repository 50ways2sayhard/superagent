import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http'
import type { AddressInfo, Socket } from 'node:net'
import { join, resolve } from 'node:path'
import { test } from 'node:test'
import type { Client } from '../../clients/cli/client.ts'
import { pause as cliPause } from '../../clients/cli/commands/admin.ts'
import { close as cliClose, rewind as cliRewind } from '../../clients/cli/commands/tasks.ts'
import type { Opts } from '../../clients/cli/options.ts'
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
      {
        env: {
          ...process.env,
          SA_CLIENT_CONFIG: join(tempDir('sa-json-cfg-'), 'client.json'),
          ...env,
        },
      },
      (err, out, errOut) =>
        done({ code: err ? Number((err as { code?: number }).code ?? 1) : 0, out, err: errOut }),
    )
  })
}

async function startStubHub(
  t: test.TestContext,
  handler: (path: string, body: any, req: IncomingMessage, res: ServerResponse) => void,
): Promise<{ url: string }> {
  const openSockets = new Set<Socket>()
  const server = createServer((req, res) => {
    const urlPath = (req.url ?? '').replace(/^\/api\/v1\//, '')
    const chunks: Buffer[] = []
    req.on('data', (c) => chunks.push(c as Buffer))
    req.on('end', () => {
      const raw = Buffer.concat(chunks).toString('utf8')
      const body = raw ? JSON.parse(raw) : {}
      handler(urlPath, body, req, res)
    })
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

function baseOpts(overrides: Partial<Opts> = {}): Opts {
  return {
    json: true,
    help: false,
    version: false,
    wait: false,
    follow: false,
    rotate: false,
    force: false,
    'no-start': false,
    'no-project': false,
    link: false,
    yes: false,
    'run-prerequisites': false,
    'skip-setup': false,
    all: false,
    'token-stdin': false,
    'readonly-debug': false,
    ...overrides,
  } as Opts
}

test('unconfirmed destructive commands on a TTY under --json fail fast with structured JSON and never print cancelled', async () => {
  const origIsTTY = process.stdin.isTTY
  const origLog = console.log
  const origErr = console.error
  Object.defineProperty(process.stdin, 'isTTY', { value: true, configurable: true })

  const stdoutLines: string[] = []
  const stderrLines: string[] = []
  console.log = (...args: unknown[]) => stdoutLines.push(args.map(String).join(' '))
  console.error = (...args: unknown[]) => stderrLines.push(args.map(String).join(' '))

  try {
    // 1. ticket close on a working ticket without --yes/--force
    const closeCalls: string[] = []
    const closeApi = {
      call: async (op: string) => {
        closeCalls.push(op)
        if (op === 'tickets') return { tickets: [{ id: 'T-WORK-1', phase: 'working' }] }
        return {}
      },
    } as unknown as Client

    const closeCode = await cliClose(closeApi, baseOpts({ json: true, yes: false, force: false }), [
      'T-WORK-1',
    ])
    assert.equal(closeCode, 1)
    assert.deepEqual(closeCalls, ['tickets'])
    const closeJson = JSON.parse(stdoutLines.join('\n')) as {
      ok: boolean
      code: string
      confirmationRequired: boolean
      ticketId: string
      error: string
    }
    assert.equal(closeJson.ok, false)
    assert.equal(closeJson.code, 'confirmation_required')
    assert.equal(closeJson.confirmationRequired, true)
    assert.equal(closeJson.ticketId, 'T-WORK-1')
    assert.match(closeJson.error, /--yes/)
    assert.equal(stderrLines.length, 0)

    // 2. pause without --yes/--force
    stdoutLines.length = 0
    const pauseCalls: string[] = []
    const pauseApi = {
      call: async (op: string) => {
        pauseCalls.push(op)
        return {}
      },
    } as unknown as Client

    const pauseCode = await cliPause(pauseApi, baseOpts({ json: true, yes: false, force: false }))
    assert.equal(pauseCode, 1)
    assert.deepEqual(pauseCalls, [])
    const pauseJson = JSON.parse(stdoutLines.join('\n')) as {
      ok: boolean
      code: string
      confirmationRequired: boolean
      error: string
    }
    assert.equal(pauseJson.ok, false)
    assert.equal(pauseJson.code, 'confirmation_required')
    assert.equal(pauseJson.confirmationRequired, true)
    assert.match(pauseJson.error, /--yes/)

    // 3. rewind with uncommitted changes without --yes/--force
    stdoutLines.length = 0
    const rewindCalls: string[] = []
    const rewindApi = {
      call: async (op: string) => {
        rewindCalls.push(op)
        if (op === 'tickets/checkpoints') {
          return {
            ticketId: 'T-RW-1',
            isGitWorkspace: true,
            hasUncommittedChanges: true,
            checkpoints: [
              {
                id: 'cp_123456',
                ticketId: 'T-RW-1',
                ref: 'refs/sa/cp_123456',
                kind: 'turn',
                createdAt: Date.now(),
              },
            ],
          }
        }
        return {}
      },
    } as unknown as Client

    const rewindCode = await cliRewind(
      rewindApi,
      baseOpts({ json: true, yes: false, force: false }),
      ['T-RW-1'],
    )
    assert.equal(rewindCode, 1)
    assert.deepEqual(rewindCalls, ['tickets/checkpoints'])
    const rewindJson = JSON.parse(stdoutLines.join('\n')) as {
      ok: boolean
      code: string
      confirmationRequired: boolean
      ticketId: string
      checkpointId: string
      error: string
    }
    assert.equal(rewindJson.ok, false)
    assert.equal(rewindJson.code, 'confirmation_required')
    assert.equal(rewindJson.confirmationRequired, true)
    assert.equal(rewindJson.ticketId, 'T-RW-1')
    assert.equal(rewindJson.checkpointId, 'cp_123456')
    assert.match(rewindJson.error, /--yes/)
  } finally {
    Object.defineProperty(process.stdin, 'isTTY', { value: origIsTTY, configurable: true })
    console.log = origLog
    console.error = origErr
  }
})

test('top-level CLI errors (UsageError, HubUnreachable, ApiError) and notFound (why/trace) emit valid JSON in --json mode', async (t) => {
  const stub = await startStubHub(t, (path, _body, _req, res) => {
    res.setHeader('content-type', 'application/json')
    if (path === 'why') {
      res.end(JSON.stringify({ outcome: 'unknown' }))
      return
    }
    if (path === 'trace') {
      res.end(JSON.stringify({ entries: [] }))
      return
    }
    if (path === 'status') {
      res.statusCode = 401
      res.end(JSON.stringify({ error: 'invalid token' }))
      return
    }
    res.statusCode = 404
    res.end(JSON.stringify({ error: `not found: ${path}` }))
  })

  const env = { SA_HUB: stub.url, SA_TOKEN: 'tok' }

  const [usageBadFlag, usageBeforeCmd, unreachable, apiErr, whyMissing, traceMissing] =
    await Promise.all([
      sa(['ask', 'hi', '--bogus', '--json'], env),
      sa(['--json', 'ask', 'hi', '--bogus'], env),
      sa(['status', '--json'], { SA_HUB: 'http://127.0.0.1:9', SA_TOKEN: 'tok' }),
      sa(['status', '--json'], env),
      sa(['why', 'T-MISSING', '--json'], env),
      sa(['trace', 'T-MISSING', '--json'], env),
    ])

  // UsageError (unknown option with raw argv --json fallback) -> exit 64
  for (const res of [usageBadFlag, usageBeforeCmd]) {
    assert.equal(res.code, 64)
    assert.equal(res.err, '')
    const body = JSON.parse(res.out) as { ok: boolean; code: string; error: string }
    assert.equal(body.ok, false)
    assert.equal(body.code, 'usage_error')
    assert.match(body.error, /Unknown option '--bogus'/)
  }

  // HubUnreachable -> exit 2
  assert.equal(unreachable.code, 2)
  assert.equal(unreachable.err, '')
  const unreachableBody = JSON.parse(unreachable.out) as {
    ok: boolean
    code: string
    error: string
  }
  assert.equal(unreachableBody.ok, false)
  assert.equal(unreachableBody.code, 'hub_unreachable')
  assert.match(unreachableBody.error, /cannot reach the hub/i)

  // ApiError -> exit 1
  assert.equal(apiErr.code, 1)
  assert.equal(apiErr.err, '')
  const apiBody = JSON.parse(apiErr.out) as {
    ok: boolean
    code: string
    status: number
    error: string
  }
  assert.equal(apiBody.ok, false)
  assert.equal(apiBody.code, 'api_error')
  assert.equal(apiBody.status, 401)
  assert.match(apiBody.error, /invalid token/i)

  // why <missing> --json and trace <missing> --json -> exit 1
  for (const res of [whyMissing, traceMissing]) {
    assert.equal(res.code, 1)
    assert.equal(res.err, '')
    const body = JSON.parse(res.out) as { ok: boolean; code: string; ref: string; error: string }
    assert.equal(body.ok, false)
    assert.equal(body.code, 'not_found')
    assert.equal(body.ref, 'T-MISSING')
    assert.match(body.error, /nothing found for T-MISSING/)
  }
})
