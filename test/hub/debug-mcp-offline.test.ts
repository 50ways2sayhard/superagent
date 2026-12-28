import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile, spawn } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { promisify } from 'node:util'
import { openStore } from '../../src/hub/store/db.ts'
import { createOfflineDebugClient, resolveOfflineDbPath } from '../../src/server/offline-debug.ts'
import {
  handleMcpMessage,
  MCP_DEBUG_TOOLS,
  type JsonRpcResponse,
} from '../../clients/cli/commands/mcp.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDir } from '../support/tmp.ts'

const execFileAsync = promisify(execFile)
const CLI_MAIN = join(process.cwd(), 'clients/cli/main.ts')

async function runCli(args: string[], extraEnv: Record<string, string> = {}) {
  try {
    const { stdout, stderr } = await execFileAsync(process.execPath, [CLI_MAIN, ...args], {
      env: {
        ...process.env,
        SUPERAGENT_CONFIG: join(tempDir('sa-cli-cfg-'), 'config.json'),
        ...extraEnv,
      },
    })
    return { code: 0, stdout, stderr }
  } catch (e: any) {
    return {
      code: typeof e?.code === 'number' ? e.code : 1,
      stdout: String(e?.stdout ?? ''),
      stderr: String(e?.stderr ?? ''),
    }
  }
}

function createOfflineFixture() {
  const dir = tempDir('sa-offline-hub-')
  const dbPath = join(dir, 'hub.db')
  const db = openStore(dbPath)
  db.prepare('INSERT OR REPLACE INTO hub_state (key, value) VALUES (?, ?)').run(
    'paused',
    '{"by":"alice"}',
  )
  db.prepare(
    'INSERT INTO journal (at, kind, data) VALUES (?, \'hub.started\', \'{"note":"Bearer secret-offline-token-12345"}\')',
  ).run(Date.now())
  db.prepare(
    "INSERT INTO effect (kind, payload, next_at, done, attempts, last_error) VALUES ('eval', '{}', 0, -1, 3, 'Bearer dead-queue-secret-9999')",
  ).run()
  db.close()
  return { dir, dbPath }
}

function spawnMcp(args: string[], extraEnv: Record<string, string> = {}) {
  const child = spawn(process.execPath, [CLI_MAIN, 'mcp', ...args], {
    stdio: ['pipe', 'pipe', 'pipe'],
    env: {
      ...process.env,
      SUPERAGENT_CONFIG: join(tempDir('sa-mcp-cfg-'), 'config.json'),
      ...extraEnv,
    },
  })

  const rl = createInterface({ input: child.stdout })
  const pending: ((line: string) => void)[] = []
  const buffered: string[] = []
  let stderr = ''

  child.stderr.setEncoding('utf8')
  child.stderr.on('data', (chunk: string) => {
    stderr += chunk
  })

  rl.on('line', (line) => {
    const waiter = pending.shift()
    if (waiter) waiter(line)
    else buffered.push(line)
  })

  const nextResponse = (timeoutMs = 5000): Promise<JsonRpcResponse> =>
    new Promise((resolve, reject) => {
      if (buffered.length > 0) {
        try {
          resolve(JSON.parse(buffered.shift()!) as JsonRpcResponse)
        } catch (e) {
          reject(e)
        }
        return
      }
      const timer = setTimeout(() => {
        reject(new Error(`timed out waiting for MCP response; stderr=${stderr}`))
      }, timeoutMs)
      pending.push((line) => {
        clearTimeout(timer)
        try {
          resolve(JSON.parse(line) as JsonRpcResponse)
        } catch (e) {
          reject(e)
        }
      })
    })

  const send = (payload: unknown) => {
    child.stdin.write(`${JSON.stringify(payload)}\n`)
  }

  const sendRaw = (line: string) => {
    child.stdin.write(`${line}\n`)
  }

  const close = async () => {
    child.stdin.end()
    await new Promise<void>((resolve) => {
      if (child.exitCode !== null) return resolve()
      child.once('exit', () => resolve())
      setTimeout(() => {
        child.kill('SIGTERM')
        resolve()
      }, 2000)
    })
    rl.close()
  }

  return { child, send, sendRaw, nextResponse, close, getStderr: () => stderr }
}

test('resolveOfflineDbPath resolves --db, --dir (with broken hub.yaml fallback), and SA_DB', () => {
  const dir = tempDir('sa-resolve-db-')
  mkdirSync(dir, { recursive: true })
  const customDb = join(dir, 'custom.db')

  assert.equal(resolveOfflineDbPath({ db: customDb }), customDb)
  assert.equal(resolveOfflineDbPath({ dir }), join(dir, 'hub.db'))

  // Broken hub.yaml falls back cleanly to <dir>/hub.db.
  writeFileSync(join(dir, 'hub.yaml'), ':::not valid yaml[[[', 'utf8')
  assert.equal(resolveOfflineDbPath({ dir }), join(dir, 'hub.db'))

  // SA_DB env var is honored when neither --db nor --dir is given.
  assert.equal(resolveOfflineDbPath({ env: { SA_DB: customDb } }), customDb)

  // Missing DB throws an informative error.
  assert.throws(
    () => createOfflineDebugClient({ db: join(dir, 'missing.db') }),
    /database file not found/,
  )
})

test('offline CLI doctor and debug subcommands work without a running Hub and redact secrets', async () => {
  const { dir, dbPath } = createOfflineFixture()

  // doctor --offline --dir returns exit code 1 because of injected dead queue, with valid JSON.
  const docOut = await runCli(['doctor', '--offline', '--dir', dir, '--json'])
  assert.equal(docOut.code, 1, docOut.stderr)
  const doc = JSON.parse(docOut.stdout) as {
    ok: boolean
    code: number
    checks: { id: string; severity: string }[]
  }
  assert.equal(doc.ok, false)
  assert.equal(
    doc.checks.some((c) => c.id === 'queues_dead' && c.severity === 'fail'),
    true,
  )

  // debug queues --offline --db redacts secrets in lastError.
  const qOut = await runCli([
    'debug',
    'queues',
    '--offline',
    '--db',
    dbPath,
    '--state',
    'dead',
    '--json',
  ])
  assert.equal(qOut.code, 0, qOut.stderr)
  assert.doesNotMatch(qOut.stdout, /dead-queue-secret-9999/)
  const queues = JSON.parse(qOut.stdout) as { counts: { effect: { dead: number } } }
  assert.equal(queues.counts.effect.dead, 1)

  // debug journal --offline --db redacts secrets in journal data.
  const jOut = await runCli([
    'debug',
    'journal',
    '--offline',
    '--db',
    dbPath,
    '--limit',
    '10',
    '--json',
  ])
  assert.equal(jOut.code, 0, jOut.stderr)
  assert.doesNotMatch(jOut.stdout, /secret-offline-token-12345/)
  const journal = JSON.parse(jOut.stdout) as { entries: { kind: string }[] }
  assert.equal(
    journal.entries.some((e) => e.kind === 'hub.started'),
    true,
  )

  // debug state kv --offline --db reads hub_state.
  const sOut = await runCli(['debug', 'state', 'kv', '--offline', '--db', dbPath, '--json'])
  assert.equal(sOut.code, 0, sOut.stderr)
  const state = JSON.parse(sOut.stdout) as { items: { key: string }[] }
  assert.equal(
    state.items.some((x) => x.key === 'paused'),
    true,
  )

  // debug bundle --offline --db --format markdown renders sanitized Markdown.
  const bOut = await runCli([
    'debug',
    'bundle',
    '--offline',
    '--db',
    dbPath,
    '--format',
    'markdown',
  ])
  assert.equal(bOut.code, 0, bOut.stderr)
  assert.match(bOut.stdout, /# SuperAgent Diagnostic Bundle/)
  assert.doesNotMatch(bOut.stdout, /dead-queue-secret-9999/)
  assert.doesNotMatch(bOut.stdout, /secret-offline-token-12345/)
})

test('handleMcpMessage enforces read-only tool schema and JSON-RPC 2.0 protocol semantics', async () => {
  const { dbPath } = createOfflineFixture()
  const backend = createOfflineDebugClient({ db: dbPath })
  try {
    const init = await handleMcpMessage(
      { jsonrpc: '2.0', id: 1, method: 'initialize', params: { protocolVersion: '2025-03-26' } },
      backend,
    )
    assert.ok(init)
    assert.equal(init.id, 1)
    assert.equal((init.result as any).protocolVersion, '2025-03-26')
    assert.equal((init.result as any).serverInfo.name, 'superagent-debug')

    const notif = await handleMcpMessage(
      { jsonrpc: '2.0', method: 'notifications/initialized' },
      backend,
    )
    assert.equal(notif, null)

    const list = await handleMcpMessage({ jsonrpc: '2.0', id: 2, method: 'tools/list' }, backend)
    assert.ok(list)
    const tools = (list.result as any).tools as {
      name: string
      annotations: { readOnlyHint: boolean; destructiveHint: boolean }
    }[]
    assert.equal(tools.length, MCP_DEBUG_TOOLS.length)
    assert.equal(tools.length, 9)
    for (const tool of tools) {
      assert.equal(tool.annotations.readOnlyHint, true)
      assert.equal(tool.annotations.destructiveHint, false)
    }

    const unknownTool = await handleMcpMessage(
      {
        jsonrpc: '2.0',
        id: 3,
        method: 'tools/call',
        params: { name: 'sa_debug_drop_db', arguments: {} },
      },
      backend,
    )
    assert.equal(unknownTool?.error?.code, -32602)

    const unknownMethod = await handleMcpMessage(
      { jsonrpc: '2.0', id: 4, method: 'resources/list' },
      backend,
    )
    assert.equal(unknownMethod?.error?.code, -32601)
  } finally {
    backend.close()
  }
})

test('superagent mcp stdio server works online with a readonly_debug token', async (t) => {
  const h = await clientHub(t)

  const created = await h.call('/api/v1/users/add', { login: 'mcp-agent', scope: 'readonly_debug' })
  assert.equal(created.status, 200)
  const dbgToken = created.body.token as string

  const proc = spawnMcp(['--hub', h.url, '--token', dbgToken])
  t.after(async () => {
    await proc.close()
  })

  // 1. initialize
  proc.send({
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: { protocolVersion: '2024-11-05' },
  })
  const initRes = await proc.nextResponse()
  assert.equal(initRes.id, 1)
  assert.equal((initRes.result as any).serverInfo.name, 'superagent-debug')

  // 2. notification (produces no response) + ping
  proc.send({ jsonrpc: '2.0', method: 'notifications/initialized' })
  proc.send({ jsonrpc: '2.0', id: 2, method: 'ping' })
  const pingRes = await proc.nextResponse()
  assert.equal(pingRes.id, 2)
  assert.deepEqual(pingRes.result, {})

  // 3. tools/list
  proc.send({ jsonrpc: '2.0', id: 3, method: 'tools/list' })
  const listRes = await proc.nextResponse()
  assert.equal(listRes.id, 3)
  const listedTools = (listRes.result as any).tools as { name: string }[]
  assert.equal(listedTools.length, 9)
  assert.ok(listedTools.some((tool) => tool.name === 'sa_debug_doctor'))
  assert.ok(listedTools.some((tool) => tool.name === 'sa_debug_bundle'))

  // 4. tools/call -> sa_debug_doctor
  proc.send({
    jsonrpc: '2.0',
    id: 4,
    method: 'tools/call',
    params: { name: 'sa_debug_doctor', arguments: {} },
  })
  const docRes = await proc.nextResponse()
  assert.equal(docRes.id, 4)
  assert.equal((docRes.result as any).isError, false)
  const docPayload = JSON.parse((docRes.result as any).content[0].text) as { ok: boolean }
  assert.equal(docPayload.ok, true)

  // 5. tools/call -> sa_debug_queues & sa_debug_journal
  proc.send({
    jsonrpc: '2.0',
    id: 5,
    method: 'tools/call',
    params: { name: 'sa_debug_queues', arguments: { state: 'all' } },
  })
  const qRes = await proc.nextResponse()
  assert.equal(qRes.id, 5)
  assert.equal((qRes.result as any).isError, false)
  assert.equal(JSON.parse((qRes.result as any).content[0].text).counts.effect.dead, 0)

  proc.send({
    jsonrpc: '2.0',
    id: 6,
    method: 'tools/call',
    params: { name: 'sa_debug_journal', arguments: { limit: 10 } },
  })
  const jRes = await proc.nextResponse()
  assert.equal(jRes.id, 6)
  assert.equal((jRes.result as any).isError, false)
  assert.ok(Array.isArray(JSON.parse((jRes.result as any).content[0].text).entries))

  // 6. tools/call -> sa_debug_bundle (markdown)
  proc.send({
    jsonrpc: '2.0',
    id: 7,
    method: 'tools/call',
    params: { name: 'sa_debug_bundle', arguments: { format: 'markdown' } },
  })
  const bRes = await proc.nextResponse()
  assert.equal(bRes.id, 7)
  assert.equal((bRes.result as any).isError, false)
  assert.match((bRes.result as any).content[0].text, /# SuperAgent Diagnostic Bundle/)

  // 7. Unknown tool & malformed JSON errors
  proc.send({
    jsonrpc: '2.0',
    id: 8,
    method: 'tools/call',
    params: { name: 'sa_debug_nope', arguments: {} },
  })
  const errToolRes = await proc.nextResponse()
  assert.equal(errToolRes.id, 8)
  assert.equal(errToolRes.error?.code, -32602)

  proc.sendRaw('{not-valid-json')
  const parseErrRes = await proc.nextResponse()
  assert.equal(parseErrRes.error?.code, -32700)
})

test('superagent mcp --offline stdio server works without a running Hub', async (t) => {
  const { dbPath } = createOfflineFixture()
  const proc = spawnMcp(['--offline', '--db', dbPath])
  t.after(async () => {
    await proc.close()
  })

  proc.send({
    jsonrpc: '2.0',
    id: 1,
    method: 'initialize',
    params: { protocolVersion: '2024-11-05' },
  })
  const initRes = await proc.nextResponse()
  assert.equal(initRes.id, 1)

  proc.send({
    jsonrpc: '2.0',
    id: 2,
    method: 'tools/call',
    params: { name: 'sa_debug_doctor', arguments: {} },
  })
  const docRes = await proc.nextResponse()
  assert.equal(docRes.id, 2)
  assert.equal((docRes.result as any).isError, false)
  const docPayload = JSON.parse((docRes.result as any).content[0].text) as { ok: boolean }
  assert.equal(docPayload.ok, false)

  proc.send({
    jsonrpc: '2.0',
    id: 3,
    method: 'tools/call',
    params: { name: 'sa_debug_state', arguments: { section: 'kv' } },
  })
  const stateRes = await proc.nextResponse()
  assert.equal(stateRes.id, 3)
  assert.equal((stateRes.result as any).isError, false)
  const statePayload = JSON.parse((stateRes.result as any).content[0].text) as {
    items: { key: string }[]
  }
  assert.equal(
    statePayload.items.some((x) => x.key === 'paused'),
    true,
  )
})
