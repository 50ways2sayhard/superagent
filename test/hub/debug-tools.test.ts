import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { chmodSync, existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { promisify } from 'node:util'
import { DatabaseSync } from 'node:sqlite'
import { stringify as stringifyYaml } from 'yaml'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { openInspector } from '../../src/hub/inspect/index.ts'
import { redactString, redactValue } from '../../src/hub/inspect/redact.ts'
import { doctor as doctorCmd, formatDoctorDetails } from '../../clients/cli/commands/debug.ts'
import { parse as parseCliArgs } from '../../clients/cli/options.ts'
import { clientHub } from '../support/client-hub.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const execFileAsync = promisify(execFile)
const CLI_MAIN = join(process.cwd(), 'clients/cli/main.ts')

async function runCli(args: string[], extraEnv: NodeJS.ProcessEnv = {}) {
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

test('openStore hardens DB file permissions to 0600 and readOnly mode blocks writes', () => {
  const dbPath = tempDbPath()
  const rw = openStore(dbPath)
  rw.prepare('INSERT OR REPLACE INTO hub_state (key, value) VALUES (?, ?)').run(
    'paused',
    '{"by":"alice"}',
  )
  rw.close()

  const mode = statSync(dbPath).mode & 0o777
  assert.equal(mode, 0o600, `expected 0600 db permissions, got ${mode.toString(8)}`)

  const ro = openStore(dbPath, { readOnly: true })
  try {
    const row = ro.prepare('SELECT value FROM hub_state WHERE key = ?').get('paused') as
      | { value: string }
      | undefined
    assert.equal(row?.value, '{"by":"alice"}')
    assert.throws(() => {
      ro.prepare('INSERT OR REPLACE INTO hub_state (key, value) VALUES (?, ?)').run('paused', '{}')
    })
  } finally {
    ro.close()
  }

  const roInspect = openInspector(dbPath, Date.now, { readOnly: true })
  try {
    const doc = roInspect.debugDoctor()
    assert.equal(doc.ok, true)
    const kv = roInspect.debugState({ section: 'kv' })
    assert.equal(kv.section, 'kv')
    assert.equal(
      (kv.items as { key: string }[]).some((x) => x.key === 'paused'),
      true,
    )
  } finally {
    roInspect.close()
  }
})

test('redact helpers scrub bearer tokens, API keys, and sensitive object keys', () => {
  const secretText =
    'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.abcdef123456 and key sk-proj-1234567890abcdef123456 and ghp_abcdefghijklmnopqrstuvwxyz123456'
  const cleaned = redactString(secretText)
  assert.doesNotMatch(cleaned, /eyJhbGci/)
  assert.doesNotMatch(cleaned, /sk-proj-/)
  assert.doesNotMatch(cleaned, /ghp_/)
  assert.match(cleaned, /\[REDACTED\]/)

  const obj = redactValue({
    login: 'alice',
    token_hash: 'deadbeef',
    apiKey: 'sk-1234567890123456789012',
    nested: { authorization: 'Bearer super-secret-token-value', ok: true },
  }) as Record<string, any>
  assert.equal(obj.login, 'alice')
  assert.equal(obj.token_hash, '[REDACTED]')
  assert.equal(obj.apiKey, '[REDACTED]')
  assert.equal(obj.nested.authorization, '[REDACTED]')
  assert.equal(obj.nested.ok, true)
})

test('readonly_debug token is allowed on diagnostic routes and rejected with 403 on write, fs, and terminal routes', async (t) => {
  const h = await clientHub(t)

  // Cannot combine admin: true with readonly_debug.
  const invalid = await h.call('/api/v1/users/add', {
    login: 'bad-dbg',
    admin: true,
    scope: 'readonly_debug',
  })
  assert.equal(invalid.status, 400)

  // Admin creates a readonly_debug user.
  const created = await h.call('/api/v1/users/add', { login: 'dbg-bot', scope: 'readonly_debug' })
  assert.equal(created.status, 200)
  assert.equal(created.body.scope, 'readonly_debug')
  const dbgToken = created.body.token as string
  assert.ok(dbgToken)

  const me = await h.call('/api/v1/whoami', {}, dbgToken)
  assert.equal(me.status, 200)
  assert.equal(me.body.login, 'dbg-bot')
  assert.equal(me.body.admin, false)
  assert.equal(me.body.scope, 'readonly_debug')

  // Allowed diagnostic GET & POST routes succeed.
  const getDoctor = await fetch(`${h.url}/api/v1/debug/doctor`, {
    headers: { authorization: `Bearer ${dbgToken}` },
  })
  assert.equal(getDoctor.status, 200)
  const docJson = await getDoctor.json()
  assert.equal(docJson.ok, true)
  assert.equal(docJson.code, 0)

  assert.equal((await h.call('/api/v1/debug/journal', { limit: 10 }, dbgToken)).status, 200)
  assert.equal((await h.call('/api/v1/debug/triggers', { limit: 10 }, dbgToken)).status, 200)
  assert.equal((await h.call('/api/v1/debug/queues', { state: 'all' }, dbgToken)).status, 200)
  assert.equal((await h.call('/api/v1/debug/state', { section: 'kv' }, dbgToken)).status, 200)
  assert.equal((await h.call('/api/v1/debug/bundle', { format: 'markdown' }, dbgToken)).status, 200)
  assert.equal((await h.call('/api/v1/status', {}, dbgToken)).status, 200)
  const getSnooze = await fetch(`${h.url}/api/v1/snooze`, {
    headers: { authorization: `Bearer ${dbgToken}` },
  })
  assert.equal(getSnooze.status, 200)

  // Write, host FS, and terminal routes are rejected with 403.
  for (const [path, body] of [
    ['/api/v1/ask', { text: 'hello' }],
    ['/api/v1/instruct', { text: 'hello' }],
    ['/api/v1/pause', { reason: 'test' }],
    ['/api/v1/users/add', { login: 'x' }],
    ['/api/v1/roles/save', { roles: [] }],
    ['/api/v1/projects/save', { projects: [] }],
    ['/api/v1/fs/dirs', {}],
    ['/api/v1/fs/read', { path: '/etc/hosts' }],
    [
      '/api/v1/snooze',
      { targetKind: 'ticket', targetId: 'T-1', snoozedUntil: Date.now() + 60_000 },
    ],
    ['/api/v1/snooze', { targetKind: 'ticket', targetId: 'T-1', clear: true }],
  ] as [string, unknown][]) {
    const res = await h.call(path, body, dbgToken)
    assert.equal(res.status, 403, `expected 403 for readonly_debug on ${path}, got ${res.status}`)
  }

  const getSnoozeMutate = await fetch(
    `${h.url}/api/v1/snooze?targetKind=ticket&targetId=T-1&snoozedUntil=${Date.now() + 60_000}`,
    { headers: { authorization: `Bearer ${dbgToken}` } },
  )
  assert.ok(getSnoozeMutate.status === 403 || getSnoozeMutate.status === 405)

  const termRes = await fetch(`${h.url}/api/v1/terminal/sessions`, {
    method: 'GET',
    headers: { authorization: `Bearer ${dbgToken}` },
  })
  assert.equal(termRes.status, 403)

  // WebSocket enforces readonly_debug route allowlist too.
  const ws = new WebSocket(
    `${h.url.replace(/^http/, 'ws')}/api/v1/ws?token=${encodeURIComponent(dbgToken)}`,
  )
  await new Promise<void>((r, j) => {
    ws.onopen = () => r()
    ws.onerror = j
  })
  t.after(() => ws.close())

  const rpc = (id: string, op: string, body: unknown = {}) =>
    new Promise<any>((resolve) => {
      const onMsg = (ev: MessageEvent) => {
        const msg = JSON.parse(String(ev.data))
        if (msg.id === id) {
          ws.removeEventListener('message', onMsg)
          resolve(msg)
        }
      }
      ws.addEventListener('message', onMsg)
      ws.send(JSON.stringify({ id, op, body }))
    })

  const wsDoc = await rpc('1', 'debug/doctor')
  assert.equal(wsDoc.ok, true)
  const wsAsk = await rpc('2', 'ask', { text: 'should be blocked' })
  assert.equal(wsAsk.ok, false)
  assert.equal(wsAsk.status, 403)
  const wsSnoozeList = await rpc('3', 'snooze', {})
  assert.equal(wsSnoozeList.ok, true)
  const wsSnoozeMutate = await rpc('4', 'snooze', {
    targetKind: 'ticket',
    targetId: 'T-1',
    snoozedUntil: Date.now() + 60_000,
  })
  assert.equal(wsSnoozeMutate.ok, false)
  assert.equal(wsSnoozeMutate.status, 403)
})

test('regular non-admin user is blocked from global debug endpoints and other users tickets, but can inspect own ticket', async (t) => {
  const h = await clientHub(t, { overrides: { allowlist: ['alice', 'bob'] } })

  // Alice creates a ticket.
  const aliceAsk = await h.call('/api/v1/ask', {
    text: 'alice task with Bearer secret-token-1234567890',
    requestId: 'dbg-alice-1',
  })
  assert.equal(aliceAsk.status, 200)
  await h.hub.drain()
  const aliceTicketId = h.hub.tickets()[0].id

  // Bob creates his own ticket.
  const bobAsk = await h.call(
    '/api/v1/ask',
    { text: 'bob own task', requestId: 'dbg-bob-1' },
    h.tokens.bob,
  )
  assert.equal(bobAsk.status, 200)
  await h.hub.drain()
  const bobTicketId = h.hub.tickets().find((x) => x.id !== aliceTicketId)!.id

  // Bob is blocked from global debug endpoints.
  for (const [path, body] of [
    ['/api/v1/debug/doctor', {}],
    ['/api/v1/debug/journal', {}],
    ['/api/v1/debug/triggers', {}],
    ['/api/v1/debug/queues', {}],
    ['/api/v1/debug/state', { section: 'kv' }],
    ['/api/v1/debug/bundle', { scope: 'hub' }],
  ] as [string, unknown][]) {
    const res = await h.call(path, body, h.tokens.bob)
    assert.equal(res.status, 403, `expected 403 for bob on ${path}, got ${res.status}`)
  }

  // Bob cannot inspect Alice's ticket, but can inspect his own ticket.
  assert.equal(
    (await h.call('/api/v1/debug/ticket', { ticketId: aliceTicketId }, h.tokens.bob)).status,
    403,
  )
  const bobOwn = await h.call('/api/v1/debug/ticket', { ticketId: bobTicketId }, h.tokens.bob)
  assert.equal(bobOwn.status, 200)
  assert.equal(bobOwn.body.ticket.id, bobTicketId)

  // Admin inspecting Alice's ticket gets redacted inputs/triggers and audit trail in journal.
  const aliceDbg = await h.call('/api/v1/debug/ticket', { ticketId: aliceTicketId })
  assert.equal(aliceDbg.status, 200)
  assert.doesNotMatch(JSON.stringify(aliceDbg.body), /secret-token-1234567890/)

  const auditJournal = await h.call('/api/v1/debug/journal', { kind: 'debug.queried', limit: 20 })
  assert.equal(auditJournal.status, 200)
  assert.ok(auditJournal.body.entries.length >= 1)
})

test('debug/doctor detects dead queues, orphaned pending assignments, and active assignments on closed tickets; debug/archive reads redacted logs', async (t) => {
  const h = await clientHub(t)

  const askRes = await h.call('/api/v1/ask', { text: 'run task', requestId: 'dbg-arch-1' })
  assert.equal(askRes.status, 200)
  await h.hub.drain()
  const ticketId = h.hub.tickets()[0].id
  const ticketDbg = await h.call('/api/v1/debug/ticket', { ticketId })
  assert.equal(ticketDbg.status, 200)
  const assignmentId = ticketDbg.body.assignments[0].id as string

  // Inject a synthetic archive dir with stderr containing a secret token.
  const fakeArchiveDir = tempDir('sa-dbg-archive-')
  mkdirSync(fakeArchiveDir, { recursive: true })
  writeFileSync(
    join(fakeArchiveDir, 'stderr.log'),
    'line 1 ok\nAuthorization: Bearer super-secret-archive-token-9999\nline 3 err\n',
    'utf8',
  )
  const db = new DatabaseSync(h.dbPath)
  t.after(() => db.close())
  db.prepare(
    "UPDATE journal SET data = json_set(data, '$.archive', ?) WHERE assignment_id = ? AND kind = 'assignment.ended'",
  ).run(fakeArchiveDir, assignmentId)

  const archRes = await h.call('/api/v1/debug/archive', {
    assignmentId,
    file: 'stderr.log',
    tailLines: 5,
  })
  assert.equal(archRes.status, 200)
  assert.equal(archRes.body.file, 'stderr.log')
  assert.doesNotMatch(archRes.body.content, /super-secret-archive-token-9999/)
  assert.match(archRes.body.content, /\[REDACTED\]/)

  // Inject anomalies into DB and verify doctor flags all of them.
  db.prepare(
    "INSERT INTO effect (kind, payload, next_at, done, attempts, last_error) VALUES ('eval', '{}', 0, -1, 5, 'Bearer leaked-err-token-12345')",
  ).run()
  db.prepare(
    "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at) VALUES ('A-orphan-1', ?, 'pending', 'work', 'p', '[]', 1, 100)",
  ).run(ticketId)

  const docRes = await h.call('/api/v1/debug/doctor', {})
  assert.equal(docRes.status, 200)
  assert.equal(docRes.body.ok, false)
  assert.equal(docRes.body.code, 1)
  const checkIds = new Set(
    (docRes.body.checks as { id: string; severity: string }[])
      .filter((c) => c.severity === 'fail')
      .map((c) => c.id),
  )
  assert.equal(checkIds.has('queues_dead'), true)
  assert.equal(checkIds.has('assignments_orphaned_pending'), true)
  assert.equal(checkIds.has('assignments_on_closed_tickets'), true)

  // debug/queues redacts lastError secrets.
  const qRes = await h.call('/api/v1/debug/queues', { state: 'dead' })
  assert.equal(qRes.status, 200)
  assert.equal(qRes.body.counts.effect.dead, 1)
  assert.doesNotMatch(JSON.stringify(qRes.body), /leaked-err-token-12345/)

  // debug/bundle works in json and markdown.
  const mdBundle = await h.call('/api/v1/debug/bundle', {
    scope: 'ticket',
    ref: ticketId,
    format: 'markdown',
  })
  assert.equal(mdBundle.status, 200)
  assert.equal(mdBundle.body.format, 'markdown')
  assert.match(mdBundle.body.markdown, /# SuperAgent Diagnostic Bundle/)
  assert.doesNotMatch(mdBundle.body.markdown, /super-secret-archive-token-9999/)
})

test('CLI doctor, debug subcommands, and user add --readonly-debug work end-to-end (including leading-dash tokens)', async (t) => {
  // Leading-dash token parsing regression check.
  const parsed = parseCliArgs(['doctor', '--token', '-leading-dash-token', '--json'])
  assert.equal(parsed.cmd, 'doctor')
  assert.equal(parsed.values.token, '-leading-dash-token')
  assert.equal(parsed.values.json, true)

  const h = await clientHub(t)

  // Create a readonly_debug user via CLI.
  const addOut = await runCli([
    'user',
    'add',
    'ext-agent',
    '--readonly-debug',
    '--hub',
    h.url,
    '--token',
    h.tokens.alice,
    '--json',
  ])
  assert.equal(addOut.code, 0, addOut.stderr)
  const added = JSON.parse(addOut.stdout) as { login: string; scope: string; token: string }
  assert.equal(added.login, 'ext-agent')
  assert.equal(added.scope, 'readonly_debug')

  // External agent runs doctor, queues, journal, and bundle using the readonly_debug token.
  const docOut = await runCli(['doctor', '--hub', h.url, '--token', added.token, '--json'])
  assert.equal(docOut.code, 0, docOut.stderr)
  assert.equal(JSON.parse(docOut.stdout).ok, true)

  const qOut = await runCli([
    'debug',
    'queues',
    '--state',
    'all',
    '--hub',
    h.url,
    '--token',
    added.token,
    '--json',
  ])
  assert.equal(qOut.code, 0, qOut.stderr)
  assert.equal(JSON.parse(qOut.stdout).counts.effect.dead, 0)

  const jOut = await runCli([
    'debug',
    'journal',
    '--since',
    '1h',
    '--limit',
    '10',
    '--hub',
    h.url,
    '--token',
    added.token,
    '--json',
  ])
  assert.equal(jOut.code, 0, jOut.stderr)
  assert.ok(Array.isArray(JSON.parse(jOut.stdout).entries))

  const bundleFile = join(tempDir('sa-cli-bundle-'), 'diag.md')
  const bOut = await runCli([
    'debug',
    'bundle',
    '--format',
    'markdown',
    '--out',
    bundleFile,
    '--hub',
    h.url,
    '--token',
    added.token,
  ])
  assert.equal(bOut.code, 0, bOut.stderr)
  assert.equal(existsSync(bundleFile), true)
  assert.match(readFileSync(bundleFile, 'utf8'), /# SuperAgent Diagnostic Bundle/)

  // Invalid debug subcommand returns usage error exit code 64.
  const badSub = await runCli(['debug', 'bogus', '--hub', h.url, '--token', added.token])
  assert.equal(badSub.code, 64)
})

test('online debug/doctor reports runtime auth checks and CLI displays remediation hints', async (t) => {
  const binDir = tempDir('sa-doc-online-bins-')
  const fakeClaude = join(binDir, 'claude')
  writeFileSync(
    fakeClaude,
    `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('2.5.0 (Claude Code)'); process.exit(0) }
if (process.argv[2] === 'auth' && process.argv[3] === 'status') {
  console.log(JSON.stringify({ loggedIn: false }))
  process.exit(1)
}
process.exit(1)
`,
  )
  chmodSync(fakeClaude, 0o755)

  const fakeCodex = join(binDir, 'codex')
  writeFileSync(
    fakeCodex,
    `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('codex-cli 0.180.0'); process.exit(0) }
if (process.argv[2] === 'login' && process.argv[3] === 'status') {
  console.log('Logged in as test@example.com')
  process.exit(0)
}
process.exit(0)
`,
  )
  chmodSync(fakeCodex, 0o755)

  const prevAnthropic = process.env.ANTHROPIC_API_KEY
  const prevOpenai = process.env.OPENAI_API_KEY
  delete process.env.ANTHROPIC_API_KEY
  delete process.env.OPENAI_API_KEY
  t.after(() => {
    if (prevAnthropic !== undefined) process.env.ANTHROPIC_API_KEY = prevAnthropic
    if (prevOpenai !== undefined) process.env.OPENAI_API_KEY = prevOpenai
  })

  const stubAgent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agents: { claude: stubAgent, codex: stubAgent },
    workRoot: tempDir('sa-doc-online-work-'),
    runtimeBins: {
      claude_code: fakeClaude,
      codex: fakeCodex,
      pi: join(binDir, 'nonexistent-pi'),
    },
    profiles: [
      {
        id: 'claude',
        agent: 'claude_code',
        provider: { name: 'anthropic', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write', 'network:git'],
        bin: fakeClaude,
      },
      {
        id: 'codex',
        agent: 'codex',
        provider: { name: 'openai', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write', 'network:git'],
        bin: fakeCodex,
      },
    ],
  })

  const h = await clientHub(t, { overrides: { executor: runner } })
  const res = await h.call('/api/v1/debug/doctor', {})
  assert.equal(res.status, 200)
  assert.equal(res.body.ok, true)

  const checks = res.body.checks as {
    id: string
    severity: string
    summary: string
    hint?: string
  }[]
  const workersCheck = checks.find((c) => c.id === 'workers_config')
  const runtimeCheck = checks.find((c) => c.id === 'runtime_clis')
  const mainCheck = checks.find((c) => c.id === 'main_session_credentials')

  assert.equal(workersCheck?.severity, 'ok')
  assert.match(workersCheck?.summary ?? '', /2 worker profile\(s\) configured/)
  assert.equal(runtimeCheck?.severity, 'warn')
  assert.match(runtimeCheck?.summary ?? '', /claude_code 2\.5\.0 \[unauthenticated\]/)
  assert.match(runtimeCheck?.summary ?? '', /codex 0\.180\.0 \[authenticated\]/)
  assert.match(runtimeCheck?.hint ?? '', /claude auth login/)
  assert.equal(mainCheck?.severity, 'warn')
  assert.match(mainCheck?.hint ?? '', /superagent setup/)

  // CLI non-JSON output renders remediation hints for warn/fail checks.
  const cliOut = await runCli(['doctor', '--hub', h.url, '--token', h.tokens.alice])
  assert.equal(cliOut.code, 0, cliOut.stderr)
  assert.match(cliOut.stdout, /\[WARN\] runtime_clis/)
  assert.match(cliOut.stdout, /hint:.*claude auth login/)
  assert.match(cliOut.stdout, /\[WARN\] main_session_credentials/)
  assert.match(cliOut.stdout, /hint:.*superagent setup/)
})

test('offline superagent doctor checks runtime auth, workers.yaml validity, and main_session credentials', async () => {
  const hubDir = tempDir('sa-doc-offline-hub-')
  const binDir = tempDir('sa-doc-offline-bins-')
  const fakeHome = tempDir('sa-doc-offline-home-')

  const dbPath = join(hubDir, 'hub.db')
  const rw = openStore(dbPath)
  rw.close()

  const fakeClaude = join(binDir, 'claude')
  writeFileSync(
    fakeClaude,
    `#!/usr/bin/env node
if (process.argv.includes('--version')) { console.log('2.6.0 (Claude Code)'); process.exit(0) }
if (process.argv[2] === 'auth' && process.argv[3] === 'status') {
  console.log('Not logged in')
  process.exit(1)
}
process.exit(1)
`,
  )
  chmodSync(fakeClaude, 0o755)

  writeFileSync(
    join(hubDir, 'hub.yaml'),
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
    join(hubDir, 'workers.yaml'),
    stringifyYaml({
      workspace: { root: join(hubDir, 'work') },
      profiles: [
        {
          id: 'claude',
          agent: 'claude_code',
          provider: { name: 'anthropic', kind: 'approved_saas' },
          satisfies: ['coder.high'],
          bin: fakeClaude,
        },
      ],
    }),
  )

  const cleanEnv: NodeJS.ProcessEnv = {
    HOME: fakeHome,
    PATH: `${binDir}:${dirname(process.execPath)}:/usr/bin:/bin`,
    ANTHROPIC_API_KEY: '',
    OPENAI_API_KEY: '',
  }

  const jsonRes = await runCli(['doctor', '--offline', '--dir', hubDir, '--json'], cleanEnv)
  assert.equal(jsonRes.code, 0, jsonRes.stderr)
  const doc = JSON.parse(jsonRes.stdout) as {
    ok: boolean
    checks: { id: string; severity: string; summary: string; hint?: string }[]
  }
  assert.equal(doc.ok, true)
  const workersCheck = doc.checks.find((c) => c.id === 'workers_config')
  const runtimeCheck = doc.checks.find((c) => c.id === 'runtime_clis')
  const mainCheck = doc.checks.find((c) => c.id === 'main_session_credentials')
  assert.equal(workersCheck?.severity, 'ok')
  assert.equal(runtimeCheck?.severity, 'warn')
  assert.match(runtimeCheck?.hint ?? '', /claude auth login/)
  assert.equal(mainCheck?.severity, 'warn')

  // Plain text offline output displays remediation hints.
  const textRes = await runCli(['doctor', '--offline', '--dir', hubDir], cleanEnv)
  assert.equal(textRes.code, 0, textRes.stderr)
  assert.match(textRes.stdout, /hint:.*claude auth login/)

  // Malformed workers.yaml causes workers_config check to fail with exit code 1.
  writeFileSync(join(hubDir, 'workers.yaml'), 'profiles: [unterminated\n')
  const brokenRes = await runCli(['doctor', '--offline', '--dir', hubDir, '--json'], cleanEnv)
  assert.equal(brokenRes.code, 1)
  const brokenDoc = JSON.parse(brokenRes.stdout) as {
    ok: boolean
    checks: { id: string; severity: string; hint?: string }[]
  }
  assert.equal(brokenDoc.ok, false)
  const brokenWorkers = brokenDoc.checks.find((c) => c.id === 'workers_config')
  assert.equal(brokenWorkers?.severity, 'fail')
  assert.match(brokenWorkers?.hint ?? '', /workers\.yaml/)
})

test('debugDoctor populates actionable hints on all 9 core checks when warn or fail', () => {
  const dbPath = tempDbPath()
  const now = 1_700_000_000_000
  const rw = openStore(dbPath)
  try {
    // 1. hub_paused
    rw.prepare('INSERT OR REPLACE INTO hub_state (key, value) VALUES (?, ?)').run(
      'paused',
      JSON.stringify({ by: 'alice', reason: 'maintenance' }),
    )

    // 2a. queues_retrying (tested before injecting dead queue)
    rw.prepare(
      "INSERT INTO effect (kind, payload, next_at, done, attempts, last_error) VALUES ('eval', '{}', ?, 0, 2, 'temporary failure')",
    ).run(now + 60_000)

    // 3. assignments_silent (running assignment on open ticket with stale journal event)
    rw.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, created_at) VALUES ('T-open', 'open-ticket', 'work', 'cli:1', ?)",
    ).run(now - 7_200_000)
    rw.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at) VALUES ('A-silent-1', 'T-open', 'running', 'work', 'p', '[]', 1, ?)",
    ).run(now - 7_200_000)
    rw.prepare(
      "INSERT INTO journal (at, kind, ticket_id, assignment_id, data) VALUES (?, 'assignment.started', 'T-open', 'A-silent-1', '{}')",
    ).run(now - 7_200_000)

    // 4. assignments_orphaned_pending (pending assignment with no launch effect)
    rw.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at) VALUES ('A-orphan-1', 'T-open', 'pending', 'work', 'p', '[]', 1, ?)",
    ).run(now - 60_000)

    // 5. assignments_on_closed_tickets (pending assignment on ended ticket)
    rw.prepare(
      "INSERT INTO ticket (id, short_name, mandate, channel, ended, created_at) VALUES ('T-closed', 'closed-ticket', 'done', 'cli:1', 'completed', ?)",
    ).run(now - 120_000)
    rw.prepare(
      "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, attempt, created_at) VALUES ('A-closed-1', 'T-closed', 'pending', 'work', 'p', '[]', 1, ?)",
    ).run(now - 60_000)

    // 6. plan_dangling_step_tickets
    const planRes = rw
      .prepare(
        "INSERT INTO plan (slug, title, initiator, created_at, updated_at) VALUES ('release-v1', 'Release v1', 'alice', ?, ?)",
      )
      .run(now - 60_000, now - 60_000)
    rw.prepare(
      "INSERT INTO plan_step (plan_id, step_key, sort_order, title, ticket_id) VALUES (?, 'deploy', 1, 'Deploy', 'T-missing-99')",
    ).run(Number(planRes.lastInsertRowid))

    // 7. proposals_expired_pending
    rw.prepare(
      "INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, status, created_at, expires_at) VALUES ('P-exp-1', 'trig-1', 'alice', 'config', 'update', 'high', 'Expired proposal', 'pending', ?, ?)",
    ).run(now - 120_000, now - 10_000)

    // 8. questions_pending
    rw.prepare(
      "INSERT INTO user_question (id, caller_kind, initiator, questions_json, status, created_at) VALUES ('Q-1', 'worker', 'alice', '[]', 'pending', ?)",
    ).run(now - 30_000)
  } finally {
    rw.close()
  }

  // 9. db_hygiene (relax mode to 0644 to trigger permissions warning)
  chmodSync(dbPath, 0o644)

  const inspectRetrying = openInspector(dbPath, () => now, { readOnly: true })
  try {
    const doc = inspectRetrying.debugDoctor()
    const byId = new Map(doc.checks.map((c) => [c.id, c]))

    assert.equal(byId.get('hub_paused')?.severity, 'warn')
    assert.match(byId.get('hub_paused')?.hint ?? '', /superagent resume/)

    assert.equal(byId.get('queues_retrying')?.severity, 'warn')
    assert.match(byId.get('queues_retrying')?.hint ?? '', /superagent debug queues/)

    assert.equal(byId.get('assignments_silent')?.severity, 'fail')
    assert.match(byId.get('assignments_silent')?.hint ?? '', /superagent debug assignment/)

    assert.equal(byId.get('assignments_orphaned_pending')?.severity, 'fail')
    assert.match(
      byId.get('assignments_orphaned_pending')?.hint ?? '',
      /superagent debug assignment/,
    )

    assert.equal(byId.get('assignments_on_closed_tickets')?.severity, 'fail')
    assert.match(byId.get('assignments_on_closed_tickets')?.hint ?? '', /superagent debug ticket/)

    assert.equal(byId.get('plan_dangling_step_tickets')?.severity, 'fail')
    assert.match(byId.get('plan_dangling_step_tickets')?.hint ?? '', /superagent debug state plans/)

    assert.equal(byId.get('proposals_expired_pending')?.severity, 'warn')
    assert.match(byId.get('proposals_expired_pending')?.hint ?? '', /superagent proposal list/)

    assert.equal(byId.get('questions_pending')?.severity, 'warn')
    assert.match(byId.get('questions_pending')?.hint ?? '', /superagent question list/)

    assert.equal(byId.get('db_hygiene')?.severity, 'warn')
    assert.match(byId.get('db_hygiene')?.hint ?? '', /chmod 600 "[^"]+"/)

    for (const ch of doc.checks) {
      if (ch.severity === 'warn' || ch.severity === 'fail') {
        assert.ok(ch.hint && ch.hint.trim().length > 0, `expected non-empty hint on ${ch.id}`)
      }
    }
  } finally {
    inspectRetrying.close()
  }

  // 2b. queues_dead
  const dbDead = new DatabaseSync(dbPath)
  try {
    dbDead
      .prepare(
        "INSERT INTO effect (kind, payload, next_at, done, attempts, last_error) VALUES ('eval', '{}', 0, -1, 5, 'fatal')",
      )
      .run()
  } finally {
    dbDead.close()
  }
  const inspectDead = openInspector(dbPath, () => now, { readOnly: true })
  try {
    const doc = inspectDead.debugDoctor()
    const deadCheck = doc.checks.find((c) => c.id === 'queues_dead')
    assert.equal(deadCheck?.severity, 'fail')
    assert.match(deadCheck?.hint ?? '', /superagent debug queues --state dead/)
  } finally {
    inspectDead.close()
  }
})

test('CLI doctor human mode prints compact bounded details and hints while preserving --json', async () => {
  assert.equal(
    formatDoctorDetails({ assignmentIds: ['A-1', 'A-2', 'A-3', 'A-4', 'A-5', 'A-6', 'A-7'] }),
    'assignments: A-1, A-2, A-3, A-4, A-5 (+2 more)',
  )
  assert.equal(
    formatDoctorDetails({ proposalIds: ['P-1', 'P-2', 'P-3', 'P-4', 'P-5', 'P-6'] }),
    'proposals: P-1, P-2, P-3, P-4, P-5 (+1 more)',
  )
  assert.equal(
    formatDoctorDetails({
      items: [
        { assignmentId: 'A-1', ticketId: 'T-1' },
        { assignmentId: 'A-2', ticketId: 'T-2' },
        { assignmentId: 'A-3', ticketId: 'T-3' },
        { assignmentId: 'A-4', ticketId: 'T-4' },
        { assignmentId: 'A-5', ticketId: 'T-5' },
        { assignmentId: 'A-6', ticketId: 'T-6' },
      ],
    }),
    'affected: A-1 (T-1), A-2 (T-2), A-3 (T-3), A-4 (T-4), A-5 (T-5) (+1 more)',
  )
  assert.equal(
    formatDoctorDetails({
      items: [{ planSlug: 'release-v1', stepKey: 'deploy', ticketId: 'T-missing' }],
    }),
    'affected: release-v1:deploy (T-missing)',
  )
  assert.equal(
    formatDoctorDetails({
      effect: { pending: 1, retrying: 2, dead: 3 },
      outbox: { pending: 0, retrying: 0, dead: 1 },
    }),
    'effect(dead=3, retrying=2, pending=1), outbox(dead=1, retrying=0, pending=0)',
  )

  const sampleView = {
    ok: false,
    code: 1,
    checkedAt: 1_700_000_000_000,
    summary: { ok: 1, warn: 1, fail: 1 },
    checks: [
      {
        id: 'queues_health',
        severity: 'ok',
        summary: 'Queues healthy',
        details: {
          effect: { pending: 0, retrying: 0, dead: 0 },
          outbox: { pending: 0, retrying: 0, dead: 0 },
        },
      },
      {
        id: 'proposals_expired_pending',
        severity: 'warn',
        summary: '6 pending control proposal(s) are past expiration',
        hint: 'Review expired proposals with `superagent proposal list`.',
        details: { proposalIds: ['P-1', 'P-2', 'P-3', 'P-4', 'P-5', 'P-6'] },
      },
      {
        id: 'assignments_orphaned_pending',
        severity: 'fail',
        summary: '7 pending assignment(s) have no queued launch effect',
        hint: 'Inspect orphaned assignments with `superagent debug assignment <id>`.',
        details: { assignmentIds: ['A-1', 'A-2', 'A-3', 'A-4', 'A-5', 'A-6', 'A-7'] },
      },
    ],
  }
  const stubApi = { call: async () => sampleView }

  const lines: string[] = []
  const origLog = console.log
  console.log = (...args: unknown[]) => {
    lines.push(args.map(String).join(' '))
  }
  try {
    const code = await doctorCmd(stubApi, parseCliArgs(['doctor']).values)
    assert.equal(code, 1)
  } finally {
    console.log = origLog
  }

  const out = lines.join('\n')
  assert.match(out, /details: proposals: P-1, P-2, P-3, P-4, P-5 \(\+1 more\)/)
  assert.match(out, /hint: Review expired proposals/)
  assert.match(out, /details: assignments: A-1, A-2, A-3, A-4, A-5 \(\+2 more\)/)
  assert.match(out, /hint: Inspect orphaned assignments/)
  // OK check details must not be rendered in human mode.
  assert.doesNotMatch(out, /effect\(dead=0/)

  const jsonLines: string[] = []
  console.log = (...args: unknown[]) => {
    jsonLines.push(args.map(String).join(' '))
  }
  try {
    const code = await doctorCmd(stubApi, parseCliArgs(['doctor', '--json']).values)
    assert.equal(code, 1)
  } finally {
    console.log = origLog
  }
  assert.deepEqual(JSON.parse(jsonLines.join('\n')), sampleView)
})
