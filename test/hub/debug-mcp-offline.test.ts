import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile, spawn } from 'node:child_process'
import { existsSync, mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { createInterface } from 'node:readline'
import { promisify } from 'node:util'
import { stringify as stringifyYaml } from 'yaml'
import { openStore } from '../../src/hub/store/db.ts'
import {
  createOfflineDebugClient,
  resolveOfflineDbPath,
  resolveOfflineHubConfigPath,
} from '../../src/server/offline-debug.ts'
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

test('offline doctor runs config and runtime checks when hub.db is missing without creating hub.db', async () => {
  const dir = tempDir('sa-offline-no-db-')
  const fakeHome = tempDir('sa-offline-no-db-home-')
  mkdirSync(dir, { recursive: true })
  writeFileSync(
    join(dir, 'hub.yaml'),
    stringifyYaml({
      port: 8787,
      public_url: 'http://localhost:8787',
      db: 'hub.db',
      admin: { login: 'me', token_sha256: '0'.repeat(64) },
      allowlist: [],
      runner_config: 'workers.yaml',
    }),
  )
  writeFileSync(
    join(dir, 'workers.yaml'),
    stringifyYaml({
      workspace: { root: join(dir, 'work') },
      profiles: [],
    }),
  )

  const env: NodeJS.ProcessEnv = {
    HOME: fakeHome,
    PATH: '/usr/bin:/bin',
    ANTHROPIC_API_KEY: '',
    OPENAI_API_KEY: '',
  }
  const client = createOfflineDebugClient({ dir, env })
  try {
    const doc = (await client.call('debug/doctor')) as {
      ok: boolean
      code: number
      checks: {
        id: string
        severity: string
        summary: string
        hint?: string
        details?: Record<string, unknown>
      }[]
    }
    assert.equal(doc.ok, true)
    assert.equal(doc.code, 0)
    const dbCheck = doc.checks.find((c) => c.id === 'database_file')
    assert.equal(dbCheck?.severity, 'warn')
    assert.match(dbCheck?.hint ?? '', /superagent serve/)
    const hubCfgCheck = doc.checks.find((c) => c.id === 'hub_config')
    assert.equal(hubCfgCheck?.severity, 'ok')
    const workersCheck = doc.checks.find((c) => c.id === 'workers_config')
    assert.ok(workersCheck)
    const runtimeCheck = doc.checks.find((c) => c.id === 'runtime_clis')
    assert.ok(runtimeCheck)

    // Strictly read-only: hub.db must not have been created.
    assert.equal(existsSync(join(dir, 'hub.db')), false)

    // Database-backed debug subcommands remain strict when hub.db is missing.
    await assert.rejects(
      () => client.call('debug/queues', { state: 'all' }),
      /database file not found/,
    )
  } finally {
    client.close()
  }
})

test('offline doctor reports invalid hub.yaml as hub_config fail and skips main_session_credentials', async () => {
  const dir = tempDir('sa-offline-bad-hub-yaml-')
  const fakeHome = tempDir('sa-offline-bad-hub-home-')
  mkdirSync(dir, { recursive: true })
  writeFileSync(join(dir, 'hub.yaml'), 'port: [unterminated\n', 'utf8')

  const env: NodeJS.ProcessEnv = {
    HOME: fakeHome,
    PATH: '/usr/bin:/bin',
    ANTHROPIC_API_KEY: '',
    OPENAI_API_KEY: '',
  }
  const client = createOfflineDebugClient({ dir, env })
  try {
    const doc = (await client.call('debug/doctor')) as {
      ok: boolean
      code: number
      checks: {
        id: string
        severity: string
        summary: string
        hint?: string
        details?: Record<string, unknown>
      }[]
    }
    assert.equal(doc.ok, false)
    assert.equal(doc.code, 1)
    const hubCfgCheck = doc.checks.find((c) => c.id === 'hub_config')
    assert.equal(hubCfgCheck?.severity, 'fail')
    assert.match(hubCfgCheck?.summary ?? '', /hub\.yaml failed to load/i)
    assert.ok(hubCfgCheck?.hint && hubCfgCheck.hint.length > 0)
    assert.equal(
      doc.checks.some((c) => c.id === 'main_session_credentials'),
      false,
      'must not emit misleading main_session_credentials warning when hub.yaml failed to load',
    )
    assert.equal(existsSync(join(dir, 'hub.db')), false)
  } finally {
    client.close()
  }
})

test('offline doctor honors SA_HUB_CONFIG for both valid and invalid custom config paths', async () => {
  const customDir = tempDir('sa-offline-custom-cfg-')
  const fakeHome = tempDir('sa-offline-custom-home-')
  mkdirSync(customDir, { recursive: true })

  const customHubPath = join(customDir, 'custom-hub.yaml')
  const customWorkersPath = join(customDir, 'custom-workers.yaml')
  writeFileSync(
    customHubPath,
    stringifyYaml({
      port: 8787,
      public_url: 'http://localhost:8787',
      db: 'custom.db',
      admin: { login: 'me', token_sha256: '0'.repeat(64) },
      allowlist: [],
      runner_config: customWorkersPath,
      main_session: { model: 'anthropic/claude-sonnet-4-5' },
    }),
  )
  writeFileSync(
    customWorkersPath,
    stringifyYaml({
      workspace: { root: join(customDir, 'work') },
      profiles: [
        {
          id: 'claude',
          agent: 'claude_code',
          provider: { name: 'anthropic', kind: 'approved_saas' },
          satisfies: ['coder.high'],
        },
      ],
    }),
  )

  const envValid: NodeJS.ProcessEnv = {
    HOME: fakeHome,
    PATH: '/usr/bin:/bin',
    SA_HUB_CONFIG: customHubPath,
    ANTHROPIC_API_KEY: 'sk-ant-test-key',
  }
  assert.equal(resolveOfflineHubConfigPath({ env: envValid }), customHubPath)
  assert.equal(resolveOfflineDbPath({ env: envValid }), join(customDir, 'custom.db'))

  const validClient = createOfflineDebugClient({ env: envValid })
  try {
    const doc = (await validClient.call('debug/doctor')) as {
      ok: boolean
      checks: { id: string; severity: string; details?: Record<string, unknown> }[]
    }
    assert.equal(doc.ok, true)
    const hubCfgCheck = doc.checks.find((c) => c.id === 'hub_config')
    assert.equal(hubCfgCheck?.severity, 'ok')
    assert.equal(hubCfgCheck?.details?.path, customHubPath)
    const workersCheck = doc.checks.find((c) => c.id === 'workers_config')
    assert.equal(workersCheck?.severity, 'ok')
    const mainCheck = doc.checks.find((c) => c.id === 'main_session_credentials')
    assert.equal(mainCheck?.severity, 'ok')
  } finally {
    validClient.close()
  }

  // Invalid config pointed to by SA_HUB_CONFIG reports hub_config failure and skips main_session_credentials.
  const badHubPath = join(customDir, 'bad-hub.yaml')
  writeFileSync(badHubPath, 'mode: remote\n', 'utf8')
  const badClient = createOfflineDebugClient({
    env: {
      HOME: fakeHome,
      PATH: '/usr/bin:/bin',
      SA_HUB_CONFIG: badHubPath,
    },
  })
  try {
    const doc = (await badClient.call('debug/doctor')) as {
      ok: boolean
      code: number
      checks: {
        id: string
        severity: string
        summary: string
        details?: Record<string, unknown>
      }[]
    }
    assert.equal(doc.ok, false)
    assert.equal(doc.code, 1)
    const hubCfgCheck = doc.checks.find((c) => c.id === 'hub_config')
    assert.equal(hubCfgCheck?.severity, 'fail')
    assert.equal(hubCfgCheck?.details?.path, badHubPath)
    assert.match(hubCfgCheck?.summary ?? '', /mode/)
    assert.equal(
      doc.checks.some((c) => c.id === 'main_session_credentials'),
      false,
    )
  } finally {
    badClient.close()
  }
})

test('offline doctor strips YAML source excerpts and redacts secrets from hub_config and workers_config errors', async () => {
  const dir = tempDir('sa-offline-redact-yaml-')
  const fakeHome = tempDir('sa-offline-redact-home-')
  mkdirSync(dir, { recursive: true })

  // Broken hub.yaml with secrets on adjacent lines (both plain password and sk- token).
  writeFileSync(
    join(dir, 'hub.yaml'),
    [
      'admin:',
      '  password: super-secret-hub-password-999',
      '  token: sk-ant-api03-hubsecret1234567890',
      'port: [unterminated',
    ].join('\n'),
    'utf8',
  )
  // Broken workers.yaml with secrets on adjacent lines (both plain value and Bearer token).
  writeFileSync(
    join(dir, 'workers.yaml'),
    [
      'env:',
      '  API_PASSWORD: super-secret-worker-password-888',
      '  AUTH_HEADER: Bearer worker-secret-bearer-7777',
      'profiles: [unterminated',
    ].join('\n'),
    'utf8',
  )

  const env: NodeJS.ProcessEnv = {
    HOME: fakeHome,
    PATH: '/usr/bin:/bin',
    ANTHROPIC_API_KEY: '',
    OPENAI_API_KEY: '',
  }
  const client = createOfflineDebugClient({ dir, env })
  try {
    const doc = (await client.call('debug/doctor')) as {
      ok: boolean
      code: number
      checks: {
        id: string
        severity: string
        summary: string
        details?: Record<string, unknown>
      }[]
    }
    assert.equal(doc.ok, false)
    assert.equal(doc.code, 1)

    const hubCfg = doc.checks.find((c) => c.id === 'hub_config')
    assert.equal(hubCfg?.severity, 'fail')
    assert.equal(hubCfg?.summary.includes('\n'), false, 'hub_config summary must be single-line')
    assert.equal(
      String(hubCfg?.details?.error ?? '').includes('\n'),
      false,
      'hub_config details.error must be single-line',
    )

    const workersCfg = doc.checks.find((c) => c.id === 'workers_config')
    assert.equal(workersCfg?.severity, 'fail')
    assert.equal(
      workersCfg?.summary.includes('\n'),
      false,
      'workers_config summary must be single-line',
    )
    assert.equal(
      String(workersCfg?.details?.error ?? '').includes('\n'),
      false,
      'workers_config details.error must be single-line',
    )

    const serialized = JSON.stringify(doc)
    assert.doesNotMatch(serialized, /super-secret-hub-password-999/)
    assert.doesNotMatch(serialized, /sk-ant-api03-hubsecret1234567890/)
    assert.doesNotMatch(serialized, /super-secret-worker-password-888/)
    assert.doesNotMatch(serialized, /worker-secret-bearer-7777/)
  } finally {
    client.close()
  }

  // Single-line schema error containing a secret token must also be redacted via redactString().
  writeFileSync(join(dir, 'hub.yaml'), 'sk-ant-api03-line1secret123456: 1\n', 'utf8')
  const client2 = createOfflineDebugClient({ dir, env })
  try {
    const doc2 = (await client2.call('debug/doctor')) as {
      ok: boolean
      checks: { id: string; severity: string; summary: string; details?: Record<string, unknown> }[]
    }
    assert.equal(doc2.ok, false)
    const hubCfg2 = doc2.checks.find((c) => c.id === 'hub_config')
    assert.equal(hubCfg2?.severity, 'fail')
    assert.match(hubCfg2?.summary ?? '', /\[REDACTED_KEY\]/)
    assert.doesNotMatch(JSON.stringify(doc2), /sk-ant-api03-line1secret123456/)
  } finally {
    client2.close()
  }
})

test('offline doctor fails explicitly when --dir does not exist or has neither hub.db nor hub.yaml', async () => {
  const parent = tempDir('sa-offline-missing-dir-')
  const fakeHome = tempDir('sa-offline-missing-dir-home-')
  const missingDir = join(parent, 'typo-does-not-exist')

  // Non-existent --dir throws immediately in createOfflineDebugClient.
  assert.throws(
    () => createOfflineDebugClient({ dir: missingDir, env: { HOME: fakeHome } }),
    /hub directory not found/,
  )

  // CLI doctor --offline --dir <non-existent> --json fails with exit code 1 and structured error.
  const cliRes = await runCli(['doctor', '--offline', '--dir', missingDir, '--json'], {
    HOME: fakeHome,
    PATH: '/usr/bin:/bin',
  })
  assert.equal(cliRes.code, 1)
  const errPayload = JSON.parse(cliRes.stdout) as {
    ok?: boolean
    error?: { message?: string } | string
  }
  assert.notEqual(errPayload.ok, true)
  const errMessage =
    typeof errPayload.error === 'string' ? errPayload.error : (errPayload.error?.message ?? '')
  assert.match(errMessage, /hub directory not found/)

  // Existing empty --dir (neither hub.db nor hub.yaml) fails doctor rather than passing as ok: true.
  const emptyDir = join(parent, 'empty-dir')
  mkdirSync(emptyDir, { recursive: true })
  const client = createOfflineDebugClient({
    dir: emptyDir,
    env: { HOME: fakeHome, PATH: '/usr/bin:/bin' },
  })
  try {
    const doc = (await client.call('debug/doctor')) as {
      ok: boolean
      code: number
      checks: { id: string; severity: string; summary: string; hint?: string }[]
    }
    assert.equal(doc.ok, false)
    assert.equal(doc.code, 1)
    const hubCfg = doc.checks.find((c) => c.id === 'hub_config')
    assert.equal(hubCfg?.severity, 'fail')
    assert.match(hubCfg?.summary ?? '', /hub\.yaml not found/)
    assert.ok(
      hubCfg?.hint?.includes(`superagent init --dir "${emptyDir}"`),
      `expected hint to suggest superagent init --dir, got: ${hubCfg?.hint}`,
    )
    assert.equal(existsSync(join(emptyDir, 'hub.db')), false)
  } finally {
    client.close()
  }
})
