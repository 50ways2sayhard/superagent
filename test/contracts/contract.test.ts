// Cross-stack protocol contract tests:
// 1. Verifies op-name parity between backend HTTP ROUTES and Flutter SuperAgentClient.
// 2. Drives a real Hub + clientApi over HTTP and checks every response against
//    checked-in golden JSON fixtures (which clients/gui/test/contract_test.dart
//    also parses with the real Dart fromJson models).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi, ROUTES } from '../../src/api/http.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { AcceptAllMainSession, ScriptedAgent } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const ROOT = resolve(import.meta.dirname, '../..')
const GOLDEN_DIR = resolve(import.meta.dirname, 'golden')

// Backend routes intentionally not called via literal `call('<op>')` in SuperAgentClient.
// (`pause` / `resume` are called dynamically via `call(paused ? 'pause' : 'resume')`.)
const ALLOWED_BACKEND_ONLY_OPS = new Set([
  'debug/archive',
  'debug/assignment',
  'debug/state',
  'debug/ticket',
  'debug/triggers',
  'decision-log/add',
  'memories/detail',
  'metrics',
  'models',
  'pause',
  'proposals',
  'replay',
  'resume',
  'sessions/notify',
  'terminal/sessions',
  'users/add',
])

test('backend ROUTES and Flutter SuperAgentClient ops stay in sync (zero 404 drift)', () => {
  const backendOps = new Set<string>(Object.keys(ROUTES))

  const guiScanDirs = [
    resolve(ROOT, 'clients/gui/lib/core/protocol'),
    resolve(ROOT, 'clients/gui/lib/core/network'),
    resolve(ROOT, 'clients/gui/lib/data/repositories'),
  ]
  const guiOps = new Set<string>()
  for (const dir of guiScanDirs) {
    if (!existsSync(dir)) continue
    for (const name of readdirSync(dir)) {
      if (!name.endsWith('.dart')) continue
      const dartSrc = readFileSync(resolve(dir, name), 'utf8')
      for (const m of dartSrc.matchAll(/(?:\bcall|_callWs)\(\s*'([^']+)'/g)) {
        guiOps.add(m[1])
      }
    }
  }

  const missingInBackend = [...guiOps].filter((op) => !backendOps.has(op)).sort()
  assert.deepEqual(
    missingInBackend,
    [],
    `GUI calls ops missing from backend ROUTES: ${missingInBackend.join(', ')}`,
  )

  const unaccountedBackendOps = [...backendOps]
    .filter((op) => !guiOps.has(op) && !ALLOWED_BACKEND_ONLY_OPS.has(op))
    .sort()
  assert.deepEqual(
    unaccountedBackendOps,
    [],
    `Backend ROUTES has ops not wired in GUI or ALLOWED_BACKEND_ONLY_OPS: ${unaccountedBackendOps.join(', ')}`,
  )
})

function normalizeDynamic(value: unknown): unknown {
  const ticketIds = new Map<string, string>()
  const assignmentIds = new Map<string, string>()
  const roleIds = new Map<string, string>()
  const projectIds = new Map<string, string>()

  const mapToken = (s: string): string => {
    let out = s.replace(/\bT-[0-9a-f]{8}\b/g, (m) => {
      let mapped = ticketIds.get(m)
      if (!mapped) {
        mapped = `T-${String(ticketIds.size + 1).padStart(8, '0')}`
        ticketIds.set(m, mapped)
      }
      return mapped
    })
    out = out.replace(/\bA-[0-9a-f]{8}\b/g, (m) => {
      let mapped = assignmentIds.get(m)
      if (!mapped) {
        mapped = `A-${String(assignmentIds.size + 1).padStart(8, '0')}`
        assignmentIds.set(m, mapped)
      }
      return mapped
    })
    out = out.replace(/\brole_[0-9a-f]{8}\b/g, (m) => {
      let mapped = roleIds.get(m)
      if (!mapped) {
        mapped = `role_${String(roleIds.size + 1).padStart(8, '0')}`
        roleIds.set(m, mapped)
      }
      return mapped
    })
    out = out.replace(/\bproj_[0-9a-f]{8}\b/g, (m) => {
      let mapped = projectIds.get(m)
      if (!mapped) {
        mapped = `proj_${String(projectIds.size + 1).padStart(8, '0')}`
        projectIds.set(m, mapped)
      }
      return mapped
    })
    out = out.replace(/\bplan_sess_[0-9a-f-]{12}\b/g, 'plan_sess_00000000-001')
    return out
  }

  const walk = (v: unknown, key?: string): unknown => {
    if (typeof v === 'string') return mapToken(v)
    if (typeof v === 'number' && (key === 'pid' || key === 'durationMs')) return 0
    if (Array.isArray(v)) return v.map((item) => walk(item))
    if (v && typeof v === 'object') {
      const out: Record<string, unknown> = {}
      for (const [k, val] of Object.entries(v as Record<string, unknown>)) {
        out[k] = walk(val, k)
      }
      return out
    }
    return v
  }
  return walk(value)
}

function assertGolden(name: string, actual: unknown) {
  const normalized = normalizeDynamic(actual)
  const file = resolve(GOLDEN_DIR, `${name}.json`)
  if (process.env.UPDATE_GOLDEN === '1') {
    mkdirSync(GOLDEN_DIR, { recursive: true })
    writeFileSync(file, JSON.stringify(normalized, null, 2) + '\n')
    return
  }
  const expected = JSON.parse(readFileSync(file, 'utf8'))
  assert.deepEqual(normalized, expected, `golden contract mismatch for ${name}.json`)
}

test('real Hub HTTP responses match checked-in golden JSON contracts', async (t) => {
  const fixedNow = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [
    { type: 'text', text: 'working' },
    { type: 'report', status: 'waiting', summary: 'awaiting human review' },
  ])
  const workRoot = tempDir('contract-work-')
  const projDir = tempDir('contract-proj-')
  const runner = new Runner({
    agent,
    workRoot,
    profiles: [
      {
        id: 'claude-high',
        agent: 'claude_code',
        provider: { name: 'anthropic', kind: 'approved_saas' },
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
      },
    ],
  })
  const hub = openHub({
    dbPath: ':memory:',
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: runner,
    now: () => fixedNow,
    buildInfo: { commit: 'deadbeef0000', dirty: false, startedAt: fixedNow },
    roles: [
      {
        id: 'role_00000001',
        name: 'coder',
        prompt: 'Write clean code',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-6',
        },
        workers: ['claude-high'],
        collaboration: 'solo',
      },
      {
        id: 'role_00000002',
        name: 'researcher',
        prompt: 'Research thoroughly',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-6',
        },
        workers: ['claude-high'],
        collaboration: 'solo',
      },
    ],
    projects: [
      {
        id: 'proj_00000001',
        name: 'demo-app',
        kind: 'local',
        path: projDir,
        ownerRole: 'coder',
        description: 'Contract test project',
      },
    ],
    cron: [
      {
        job: 'nightly-check',
        enabled: true,
        prompt: 'Run nightly check',
        every_ms: 86_400_000,
        role: 'coder',
        project: 'demo-app',
      },
    ],
  })
  hub.recordDecision({
    kind: 'decided',
    topic: 'API contract',
    quote: 'Verify real Hub payloads against Dart models',
    by: 'alice',
    scope: 'demo-app',
  })
  hub.createPlan({
    title: 'Contract Demo Plan',
    slug: 'contract-demo-plan',
    summary: 'Seed plan for cross-stack contract verification',
    bodyMarkdown: '## Plan\n- Verify JSON schema',
    project: 'demo-app',
    initiator: 'alice',
    steps: [{ stepKey: 's1', title: 'Step 1', role: 'coder' }],
  })

  const api = createClientApi(hub.apiDeps)
  const server = createServer((req, res) => {
    if (req.url?.startsWith('/api/')) return api.clientApi(req, res)
    res.writeHead(404).end()
  })
  await new Promise<void>((r) => server.listen(0, '127.0.0.1', r))
  t.after(async () => {
    server.closeAllConnections()
    await new Promise<void>((r) => server.close(() => r()))
    await hub.close()
  })

  const url = `http://127.0.0.1:${(server.address() as AddressInfo).port}`
  const token = hub.users.add('alice', { admin: true })
  const call = async (path: string, body?: unknown, method: 'GET' | 'POST' = 'POST') => {
    const res = await fetch(url + path, {
      method,
      headers: {
        authorization: `Bearer ${token}`,
        ...(method === 'POST' ? { 'content-type': 'application/json' } : {}),
      },
      ...(method === 'POST' ? { body: JSON.stringify(body ?? {}) } : {}),
    })
    return { status: res.status, body: await res.json() }
  }

  // Create an open ticket so tickets, conversation, and roles/save 409 activeTickets are populated.
  const instructRes = await call('/api/v1/instruct', {
    text: 'Implement feature X',
    requestId: 'contract-req-1',
    role: 'coder',
  })
  assert.equal(instructRes.status, 200)
  await hub.drain()

  const health = await call('/api/v1/health', undefined, 'GET')
  assert.equal(health.status, 200)
  assertGolden('health', health.body)

  const whoami = await call('/api/v1/whoami', {})
  assert.equal(whoami.status, 200)
  assertGolden('whoami', whoami.body)

  const status = await call('/api/v1/status', {})
  assert.equal(status.status, 200)
  assertGolden('status', status.body)

  const roles = await call('/api/v1/roles', {})
  assert.equal(roles.status, 200)
  assertGolden('roles', roles.body)

  const roles409 = await call('/api/v1/roles/save', { delete: 'coder' })
  assert.equal(roles409.status, 409)
  assert.ok(Array.isArray(roles409.body.activeTickets) && roles409.body.activeTickets.length === 1)
  assertGolden('roles_save_409', roles409.body)

  const profiles = await call('/api/v1/profiles', {})
  assert.equal(profiles.status, 200)
  assertGolden('profiles', profiles.body)

  const projects = await call('/api/v1/projects', {})
  assert.equal(projects.status, 200)
  // Normalize temp projDir path for cross-machine determinism.
  const projectsClean = JSON.parse(
    JSON.stringify(projects.body).replaceAll(projDir, '/tmp/demo-app'),
  )
  assertGolden('projects', projectsClean)

  const tickets = await call('/api/v1/tickets', {})
  assert.equal(tickets.status, 200)
  assertGolden('tickets', tickets.body)

  const conversation = await call('/api/v1/conversation', { after: 0 })
  assert.equal(conversation.status, 200)
  assertGolden('conversation', conversation.body)

  const plans = await call('/api/v1/plans', {})
  assert.equal(plans.status, 200)
  assertGolden('plans', plans.body)

  const decisionLog = await call('/api/v1/decision-log', {})
  assert.equal(decisionLog.status, 200)
  assertGolden('decision_log', decisionLog.body)

  const usage = await call('/api/v1/usage', {})
  assert.equal(usage.status, 200)
  assertGolden('usage', usage.body)

  const cron = await call('/api/v1/cron', {})
  assert.equal(cron.status, 200)
  assertGolden('cron', cron.body)

  const questions = await call('/api/v1/questions', {})
  assert.equal(questions.status, 200)
  assertGolden('questions', questions.body)
})
