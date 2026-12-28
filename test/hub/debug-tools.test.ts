import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFile } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { promisify } from 'node:util'
import { DatabaseSync } from 'node:sqlite'
import { openStore } from '../../src/hub/store/db.ts'
import { openInspector } from '../../src/hub/inspect/index.ts'
import { redactString, redactValue } from '../../src/hub/inspect/redact.ts'
import { parse as parseCliArgs } from '../../clients/cli/options.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const execFileAsync = promisify(execFile)
const CLI_MAIN = join(process.cwd(), 'clients/cli/main.ts')

async function runCli(args: string[]) {
  try {
    const { stdout, stderr } = await execFileAsync(process.execPath, [CLI_MAIN, ...args], {
      env: { ...process.env, SUPERAGENT_CONFIG: join(tempDir('sa-cli-cfg-'), 'config.json') },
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
