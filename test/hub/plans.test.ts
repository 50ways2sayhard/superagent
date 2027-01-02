// Plan Mode P1 tests: read-only-mode, SQLite INTEGER statuses, plan_step_dep DAG validation,
// `/plan` drafting via Role tools, auto & backlog execution, dependency auto-unlock,
// materialized status transitions, Markdown export, project rename cascade, and Client API.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { execFileSync } from 'node:child_process'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type {
  PlanCardEvent,
  PlanEngine,
  PlanSessions,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type {
  Candidate,
  MainSession,
  RelayCard,
  Route,
} from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import {
  checkReadOnlyToolCall,
  isMutatingShellCommand,
} from '../../src/adapters/sessions/shared/read-only-mode.ts'
import { roleExtension } from '../../src/adapters/sessions/role/role-tools.ts'
import {
  PLAN_STATUS_CODE,
  completePlanForAcceptance,
  computePlanStatusCode,
  createPlan,
  getPlanDetail,
  publishPlanArtifact,
  validatePlanSteps,
} from '../../src/hub/orchestration/plans/plans.ts'
import { openStore, type Db } from '../../src/hub/store/db.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import {
  extractPlanMentions,
  extractRoleMentions,
  parseSlashCommand,
} from '../../src/hub/shared/mentions.ts'
import { extractProjectMentions } from '../../src/hub/shared/projects.ts'
import type { ProjectConfig, RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { isReadOnlyAssignment } from '../../src/protocol/assignment.ts'
import { isReadOnlyContext } from '../../src/adapters/runner/agents/adapter.ts'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import { CodexAdapter } from '../../src/adapters/runner/agents/codex.ts'
import { PiAdapter } from '../../src/adapters/runner/agents/pi.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'

class ScriptedMainSession implements MainSession {
  engine!: SessionEngine
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
  }
  async relay(card: RelayCard): Promise<void> {
    const ctx = this.engine.reportContext(card.reportId)
    if (!('error' in ctx)) this.engine.deliver(card.reportId, ctx.summary ?? ctx.status)
  }
}

class ScriptedRoleSessions implements RoleSessions {
  engine!: RoleEngine
  cards: RoleCard[] = []
  handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>
  constructor(handler: (engine: RoleEngine, card: RoleCard) => void | Promise<void>) {
    this.handler = handler
  }
  bind(e: RoleEngine) {
    this.engine = e
  }
  async send(card: RoleCard): Promise<void> {
    this.cards.push(card)
    await this.handler(this.engine, card)
  }
}

const PROFILES: ProfileInfo[] = [
  {
    id: 'w-coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
  {
    id: 'w-arch',
    agent: 'codex',
    provider: { name: 'openai', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
]

const ROLES: RoleConfig[] = [
  {
    name: 'architect',
    prompt: 'You design plans.',
    model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5.5' },
    workers: ['w-arch'],
    collaboration: 'delegate',
  },
  {
    name: 'coder',
    prompt: 'You write code.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-5-5' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
]

async function startApiServer(hub: ReturnType<typeof openHub>) {
  const clientApiHandlers = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => clientApiHandlers.clientApi(req, res))
  srv.on('upgrade', (req, socket, head) => {
    if (req.url?.startsWith('/api/v1/ws')) return clientApiHandlers.clientWs(req, socket, head)
    socket.destroy()
  })
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', r))
  const port = (srv.address() as AddressInfo).port
  const baseUrl = `http://127.0.0.1:${port}`
  const api = async (
    op: string,
    token: string,
    body?: unknown,
    method: 'GET' | 'POST' = 'POST',
  ) => {
    const url =
      method === 'GET' && body && typeof body === 'object'
        ? `${baseUrl}/api/v1/${op}?${new URLSearchParams(
            Object.entries(body as Record<string, unknown>)
              .filter(([, v]) => v !== undefined)
              .map(([k, v]) => [k, String(v)]),
          ).toString()}`
        : `${baseUrl}/api/v1/${op}`
    const res = await fetch(url, {
      method,
      headers: {
        authorization: `Bearer ${token}`,
        ...(method === 'POST' ? { 'content-type': 'application/json' } : {}),
      },
      ...(method === 'POST' ? { body: JSON.stringify(body ?? {}) } : {}),
    })
    return { status: res.status, data: (await res.json()) as any }
  }
  return { srv, api, port }
}

test('read-only-mode blocks write/edit and mutating bash while allowing read-only shell commands', () => {
  assert.ok(
    checkReadOnlyToolCall({ name: 'write', arguments: { path: 'a.ts', content: 'x' } })?.block,
  )
  assert.ok(checkReadOnlyToolCall({ name: 'edit', arguments: { path: 'a.ts' } })?.block)
  assert.equal(checkReadOnlyToolCall({ name: 'read', arguments: { path: 'a.ts' } }), undefined)

  // Mutating shell commands blocked
  assert.equal(isMutatingShellCommand('echo hi > out.txt'), true)
  assert.equal(isMutatingShellCommand('cat a.ts | tee b.ts'), true)
  assert.equal(isMutatingShellCommand('rm -rf tmp'), true)
  assert.equal(isMutatingShellCommand('sed -i "" "s/a/b/" foo.ts'), true)
  assert.equal(isMutatingShellCommand('git commit -m "x"'), true)
  assert.equal(isMutatingShellCommand('npm install lodash'), true)
  assert.ok(
    checkReadOnlyToolCall({ name: 'bash', arguments: { command: 'touch newfile.txt' } })?.block,
  )

  // Read-only shell commands allowed (including benign stderr redirects)
  assert.equal(isMutatingShellCommand('ls -la src/'), false)
  assert.equal(isMutatingShellCommand('rg "plan" src/ 2>/dev/null'), false)
  assert.equal(isMutatingShellCommand('git status && git diff --stat 2>&1'), false)
  assert.equal(isMutatingShellCommand('git log -n 5 --oneline'), false)
  assert.equal(
    checkReadOnlyToolCall({ name: 'bash', arguments: { command: 'rg "foo" src/' } }),
    undefined,
  )
})

test('readOnly flag flows through protocol and all three runner adapters', () => {
  assert.equal(isReadOnlyAssignment({ role: 'work' }), false)
  assert.equal(isReadOnlyAssignment({ role: 'review' }), true)
  assert.equal(isReadOnlyAssignment({ role: 'work', readOnly: true }), true)
  assert.equal(isReadOnlyContext({ role: 'work', readOnly: true }), true)

  const baseCtx = {
    ticketId: 'T-1',
    assignmentId: 'A-1',
    shortName: 'plan-1',
    dir: '/tmp/ws',
    prompt: 'inspect',
    contextFile: '/tmp/ctx/context.json',
    role: 'work' as const,
    readOnly: true,
  }
  const claudeArgs = (new ClaudeCodeAdapter() as any).args(
    baseCtx,
    'inspect',
    'ref-1',
    'new',
  ) as string[]
  assert.ok(claudeArgs.includes('--disallowedTools'))
  assert.ok(claudeArgs[claudeArgs.indexOf('--disallowedTools') + 1].includes('Write'))
  assert.ok(claudeArgs[claudeArgs.indexOf('--disallowedTools') + 1].includes('Edit'))

  const codexArgs = (new CodexAdapter() as any).args(baseCtx, 'inspect', '', 'new') as string[]
  assert.equal(codexArgs[codexArgs.indexOf('-s') + 1], 'read-only')

  const piArgs = (new PiAdapter() as any).args(baseCtx, 'inspect', 'sa-1', 'new') as string[]
  assert.ok(piArgs.includes('--exclude-tools'))
  assert.equal(piArgs[piArgs.indexOf('--exclude-tools') + 1], 'edit,write')
})

test('mentions: parseSlashCommand and extractPlanMentions do not collide with @role or @project', () => {
  assert.deepEqual(parseSlashCommand('/plan 设计鉴权重构'), {
    command: 'plan',
    body: '设计鉴权重构',
  })
  assert.equal(parseSlashCommand('hello /plan'), null)

  const plans = [
    { id: 1, slug: 'auth-refactor' },
    { id: 2, slug: 'coder' },
  ]
  const projects: ProjectConfig[] = [{ name: 'coder', kind: 'local', path: '/tmp/coder' }]
  const text = '@plan:coder 请帮我执行 @coder 相关的重构'
  assert.deepEqual(
    extractPlanMentions(text, plans).map((p) => p.slug),
    ['coder'],
  )
  assert.deepEqual(
    extractRoleMentions(text, ROLES).map((r) => r.name),
    ['coder'],
  )
  assert.deepEqual(extractProjectMentions('@plan:coder 开始执行', projects), [])
})

test('validatePlanSteps detects duplicate keys, cycles, unknown deps, and unknown roles', () => {
  const validRoles = new Set(['architect', 'coder'])
  assert.equal(
    validatePlanSteps(
      [
        { stepKey: 'S1', title: 'Step 1', role: 'coder' },
        { stepKey: 'S2', title: 'Step 2', dependsOn: ['S1'] },
      ],
      validRoles,
    ).ok,
    true,
  )
  assert.equal(
    validatePlanSteps(
      [
        { stepKey: 'S1', title: 'A', dependsOn: ['S2'] },
        { stepKey: 'S2', title: 'B', dependsOn: ['S1'] },
      ],
      validRoles,
    ).ok,
    false,
  )
  assert.equal(
    validatePlanSteps([{ stepKey: 'S1', title: 'A', role: 'unknown' }], validRoles).ok,
    false,
  )
  assert.equal(
    validatePlanSteps([{ stepKey: 'S1', title: 'A', dependsOn: ['S9'] }], validRoles).ok,
    false,
  )
})

test('end-to-end /plan drafting via Role tools, auto execution with dependency unlock, and materialized INTEGER statuses', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-work-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-plans-proj-'))
  const dbPath = tempDbPath()
  const projects: ProjectConfig[] = [
    { name: 'demo', kind: 'local', path: projDir, ownerRole: 'coder' },
  ]

  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [
    {
      type: 'report',
      status: 'ready',
      summary: 'step done',
      deliverable: { title: 'Step Output', body: 'Implemented cleanly' },
    },
  ])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const mode = engine.ticketMode?.(card.ticketId)
      if (mode === 'plan') {
        const up = engine.updatePlan!(card.ticketId, card.role, {
          title: 'Auth Refactor Plan',
          slug: 'auth-refactor',
          summary: 'Split auth into token service and middleware',
          bodyMarkdown: '# Auth Refactor\n\n1. Token service\n2. Middleware',
        })
        assert.equal(up.ok, true)
        const set = engine.setPlanSteps!(card.ticketId, card.role, {
          steps: [
            {
              stepKey: 'S1',
              title: 'Build token service',
              description: 'Create JWT helper',
              role: 'coder',
            },
            {
              stepKey: 'S2',
              title: 'Wire middleware',
              description: 'Use JWT helper',
              role: 'coder',
              dependsOn: ['S1'],
            },
          ],
        })
        assert.equal(set.ok, true)
        const patch = engine.patchPlanStep!(card.ticketId, card.role, {
          action: 'upsert',
          step: {
            stepKey: 'S2',
            title: 'Wire auth middleware',
            description: 'Use JWT helper + tests',
            role: 'coder',
            dependsOn: ['S1'],
          },
        })
        assert.equal(patch.ok, true)
        const sub = engine.submitPlan!(card.ticketId, card.role)
        assert.equal(sub.ok, true)
        const rep = await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Plan ready for review.',
        })
        assert.equal(rep.ok, true)
        return
      }
      // Execution ticket: complete directly on first dispatch unless we want to test waiting first
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      // Verify plan blueprint was injected into execution ticket context
      assert.ok(ctx.inputs.some((i) => i.source === 'plan' && i.text.includes('Auth Refactor')))
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: `Completed ${card.ticketId}`,
        deliverable: { title: `Deliverable ${card.ticketId}`, body: 'All green' },
      })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    projects,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. Send /plan via instruct
    const inst = await api('instruct', token, {
      requestId: 'req-plan-1',
      text: '/plan @architect @demo 重构登录鉴权',
    })
    assert.equal(inst.status, 200)
    await hub.drain()

    // 2. Verify Plan created, submitted, status=pending_review (INTEGER 1 in DB), and planCard in conversation
    const listed = await api('plans', token, {}, 'GET')
    assert.equal(listed.status, 200)
    assert.equal(listed.data.plans.length, 1)
    const planSummary = listed.data.plans[0]
    assert.equal(planSummary.slug, 'auth-refactor')
    assert.equal(planSummary.status, 'pending_review')
    assert.equal(planSummary.project, 'demo')
    assert.equal(planSummary.stepCount, 2)

    const rawDb = new DatabaseSync(dbPath)
    const rawPlan = rawDb
      .prepare('SELECT id, status FROM plan WHERE slug = ?')
      .get('auth-refactor') as { id: number; status: number }
    assert.equal(rawPlan.status, PLAN_STATUS_CODE.pending_review)
    const depCount = (
      rawDb.prepare('SELECT COUNT(*) AS n FROM plan_step_dep').get() as { n: number }
    ).n
    assert.equal(depCount, 1)
    rawDb.close()

    const conv = await api('conversation', token, {}, 'GET')
    assert.ok(
      conv.data.items.some(
        (i: any) => i.planCard?.slug === 'auth-refactor' && i.planCard?.stepCount === 2,
      ),
    )

    // 3. Execute plan in auto mode: S1 starts immediately, S2 unlocks automatically after S1 completes -> plan status becomes completed (4)
    const execRes = await api('plans/execute', token, { slug: 'auth-refactor', mode: 'auto' })
    assert.equal(execRes.status, 200)
    assert.equal(execRes.data.createdTicketIds.length, 2)
    assert.equal(execRes.data.startedTicketIds.length, 1) // Only S1 starts immediately; S2 waits for S1
    await hub.drain()

    const detailRes = await api('plans/detail', token, { slug: 'auth-refactor' }, 'GET')
    assert.equal(detailRes.status, 200)
    assert.equal(detailRes.data.plan.status, 'pending_acceptance')
    assert.equal(detailRes.data.plan.completedTaskCount, 2)
    assert.equal(detailRes.data.plan.totalTaskCount, 2)
    assert.ok(detailRes.data.plan.artifacts.length >= 3) // summary + plan doc + 2 step deliverables
    assert.ok(
      detailRes.data.plan.roleDetails.some((r: any) => r.role === 'architect' && r.isAuthor),
    )
    assert.ok(detailRes.data.plan.roleDetails.some((r: any) => r.role === 'coder' && r.isExecutor))

    // Explicit acceptance transitions pending_acceptance (7) -> completed (4)
    const acceptRes = await api('plans/accept', token, { slug: 'auth-refactor' })
    assert.equal(acceptRes.status, 200)
    assert.equal(acceptRes.data.plan.status, 'completed')

    // Verify bound step protection on manual edit
    const badUpdate = await api('plans/update', token, {
      slug: 'auth-refactor',
      steps: [{ stepKey: 'S1', title: 'Only S1' }], // dropping bound S2 must fail with 409
    })
    assert.equal(badUpdate.status, 409)

    // Export to local project .superagent/plans/auth-refactor.md
    const exp = await api('plans/export', token, { slug: 'auth-refactor', writeToProject: true })
    assert.equal(exp.status, 200)
    const writtenPath = exp.data.export.writtenPath as string
    assert.ok(writtenPath.endsWith(join('.superagent', 'plans', 'auth-refactor.md')))
    assert.equal(existsSync(writtenPath), true)
    const md = readFileSync(writtenPath, 'utf8')
    assert.ok(md.includes('slug: auth-refactor'))
    assert.ok(md.includes('Wire auth middleware'))

    // Project rename cascades plan.project_name
    const ren = await api('projects/save', token, {
      renameFrom: 'demo',
      project: { name: 'demo-renamed', kind: 'local', path: projDir, ownerRole: 'coder' },
    })
    assert.equal(ren.status, 200)
    const afterRename = await api('plans/detail', token, { slug: 'auth-refactor' }, 'GET')
    assert.equal(afterRename.data.plan.project, 'demo-renamed')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('manual plan creation, backlog execution mode, start-backlog, needs_attention, cancel, and archive', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-backlog-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [])
  const runner = new Runner({ agents: { 'w-coder': agent }, profiles: PROFILES, workRoot })
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      // Escalate as waiting to verify plan transitions to needs_attention (3)
      await engine.report(card.ticketId, card.role, {
        status: 'waiting',
        summary: 'Need clarification from human',
      })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Manual Backlog Plan',
      summary: 'Created manually',
      bodyMarkdown: '# Manual Plan',
      steps: [
        { stepKey: 'S1', title: 'Task One', role: 'coder' },
        { stepKey: 'S2', title: 'Task Two', role: 'coder', dependsOn: ['S1'] },
      ],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id
    assert.equal(created.data.plan.status, 'pending_review')

    // Execute in backlog mode: creates 2 tickets, starts 0
    const execBacklog = await api('plans/execute', token, { planId, mode: 'backlog' })
    assert.equal(execBacklog.status, 200)
    assert.equal(execBacklog.data.createdTicketIds.length, 2)
    assert.equal(execBacklog.data.startedTicketIds.length, 0)
    assert.equal(execBacklog.data.backlogTicketIds.length, 2)
    assert.equal(execBacklog.data.plan.status, 'pending_review')
    assert.equal(execBacklog.data.plan.backlogTaskCount, 2)

    // Start backlog tasks -> S1 runs and reports waiting -> plan status materializes as needs_attention
    const started = await api('plans/start-backlog', token, { planId })
    assert.equal(started.status, 200)
    assert.equal(started.data.startedTicketIds.length, 1) // S1 unblocked; S2 still waits for S1
    await hub.drain()

    const detail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detail.data.plan.status, 'needs_attention')
    assert.equal(detail.data.plan.needsAttentionCount, 1)

    // Cancel & archive & unarchive
    const cancelled = await api('plans/cancel', token, { planId, stopRunningTickets: true })
    assert.equal(cancelled.status, 200)
    assert.equal(cancelled.data.plan.status, 'cancelled')

    const archived = await api('plans/archive', token, { planId })
    assert.equal(archived.status, 200)
    assert.equal(archived.data.plan.status, 'archived')

    const activeList = await api('plans', token, {}, 'GET')
    assert.equal(activeList.data.plans.length, 0)
    const allList = await api('plans', token, { includeArchived: true }, 'GET')
    assert.equal(allList.data.plans.length, 1)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('a Plan step ticket rejects ask_user_question so PlanSession mediates escalation', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-step-question-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const runner = new Runner({
    agents: { 'w-coder': new ScriptedAgent(() => []) },
    profiles: PROFILES,
    workRoot,
  })
  let result: ReturnType<NonNullable<RoleEngine['askUserQuestion']>> | undefined
  let dispatched = false
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch' || dispatched) return
    dispatched = true
    result = engine.askUserQuestion!(card.ticketId, card.role, {
      questions: [{ prompt: 'Step needs a decision', options: [{ key: 'A', label: '继续' }] }],
    })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Step Question Guard Plan',
      summary: 'Created manually',
      bodyMarkdown: '# Manual Plan',
      steps: [{ stepKey: 'S1', title: 'Task One', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const exec = await api('plans/execute', token, { planId: created.data.plan.id, mode: 'auto' })
    assert.equal(exec.status, 200)
    await hub.drain()

    assert.equal(dispatched, true, 'the Plan step must have dispatched to its role')
    assert.equal(result?.ok, false)
    assert.match(result && !result.ok ? result.error : '', /Plan step/)
    const db = new DatabaseSync(dbPath)
    try {
      const qRows = db.prepare('SELECT 1 FROM user_question').all()
      assert.equal(qRows.length, 0, 'a rejected ask_user_question must not persist a question')
    } finally {
      db.close()
    }
  } finally {
    srv.close()
    await hub.close()
  }
})

test('ad-hoc tickets bound to a plan are not execution evidence in status derivation', () => {
  const db = openStore(tempDbPath())
  const now = 1_700_000_000_000
  const c = { db, now: () => now }
  db.prepare(
    "INSERT INTO plan (slug, title, initiator, status, created_at, updated_at) VALUES ('p-adhoc', 'P', 'alice', ?, ?, ?)",
  ).run(PLAN_STATUS_CODE.pending_review, now, now)
  const planId = Number(db.prepare('SELECT id FROM plan WHERE slug = ?').get('p-adhoc')!.id)
  db.prepare(
    "INSERT INTO plan_step (plan_id, step_key, sort_order, title) VALUES (?, 'S1', 0, 'Step One')",
  ).run(planId)

  // A gui instruct merely mentioning @plan binds plan_id but never expands a step:
  // it must not flip the plan to executing — no step ever started.
  db.prepare(
    "INSERT INTO ticket (id, short_name, mandate, channel, plan_id, created_at) VALUES ('T-adhoc', 'adhoc', '{}', '{}', ?, ?)",
  ).run(planId, now)
  assert.equal(computePlanStatusCode(c, planId), PLAN_STATUS_CODE.pending_review)

  // A real step-expansion ticket (plan_step_id set) is execution evidence.
  const stepId = Number(db.prepare('SELECT id FROM plan_step WHERE plan_id = ?').get(planId)!.id)
  db.prepare(
    "INSERT INTO ticket (id, short_name, mandate, channel, plan_id, plan_step_id, created_at) VALUES ('T-step', 'step', '{}', '{}', ?, ?, ?)",
  ).run(planId, stepId, now)
  db.prepare("UPDATE plan_step SET ticket_id = 'T-step' WHERE id = ?").run(stepId)
  assert.equal(computePlanStatusCode(c, planId), PLAN_STATUS_CODE.executing)
  db.close()
})

test('P3 Main Session Router: @plan:xxx evalContext, readPlan, executePlan with roleOverrides, revisePlan, and ad-hoc route(planId)', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-router-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'done', deliverable: { title: 'Out', body: 'ok' } },
  ])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = routerEngine.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        if (ctx.mentionedPlans?.length) {
          const mp = ctx.mentionedPlans[0]
          const full = routerEngine.readPlan!(mp.slug)
          assert.ok(!('error' in full))
          if (ctx.text.includes('修改方案')) {
            const rev = routerEngine.revisePlan!({
              triggerId: c.triggerId,
              planRef: mp.slug,
              role: 'architect',
            })
            assert.equal(rev.ok, true)
            continue
          }
          if (ctx.text.includes('追加安全审查')) {
            const res = routerEngine.route([
              { triggerId: c.triggerId, decision: 'accept', role: 'coder', planId: mp.id },
            ])
            assert.deepEqual(res.applied, [c.triggerId])
            continue
          }
          const exec = routerEngine.executePlan!({
            triggerId: c.triggerId,
            planRef: mp.slug,
            mode: 'auto',
            stepKeys: ['S1'],
            roleOverrides: { S1: 'coder' },
          })
          assert.equal(exec.ok, true)
          // Idempotent repeat must dedupe cleanly
          const repeat = routerEngine.executePlan!({
            triggerId: c.triggerId,
            planRef: mp.slug,
            mode: 'auto',
          })
          assert.equal(repeat.ok, true)
          if (repeat.ok) assert.equal(repeat.deduped, true)
          continue
        }
        routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' || card.kind === 'followup') {
      if (engine.ticketMode?.(card.ticketId) === 'plan') {
        engine.updatePlan!(card.ticketId, card.role, { bodyMarkdown: '# Revised Plan v2' })
        engine.submitPlan!(card.ticketId, card.role)
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Revised plan submitted',
        })
      } else {
        await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Task done' })
      }
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Router Auto Assign Plan',
      slug: 'router-plan',
      bodyMarkdown: '# Original Plan',
      steps: [
        { stepKey: 'S1', title: 'Step 1 (unassigned role)' },
        { stepKey: 'S2', title: 'Step 2', dependsOn: ['S1'] },
      ],
    })
    assert.equal(created.status, 200)

    // 1. `@plan:router-plan 开始执行` -> Router calls read_plan + execute_plan(S1, roleOverrides: {S1: coder})
    await api('instruct', token, { requestId: 'r-exec-1', text: '@plan:router-plan 开始执行' })
    await hub.drain()
    const afterExec = await api('plans/detail', token, { slug: 'router-plan' }, 'GET')
    assert.equal(afterExec.data.plan.expandedStepCount, 1)
    assert.equal(afterExec.data.plan.completedTaskCount, 1)
    const convAfterExec = await api('conversation', token, {}, 'GET')
    assert.equal(
      (convAfterExec.data.items as Array<{ planCard?: unknown }>).filter((i) => i.planCard).length,
      0,
      'execute_plan via Router must not emit duplicate planCard in main session',
    )

    // 2. `@plan:router-plan 追加安全审查` -> Router calls route(accept, planId)
    await api('instruct', token, { requestId: 'r-adhoc-1', text: '@plan:router-plan 追加安全审查' })
    await hub.drain()
    const afterAdhoc = await api('plans/detail', token, { slug: 'router-plan' }, 'GET')
    assert.equal(afterAdhoc.data.plan.totalTaskCount, 2)

    // 3. `@plan:router-plan 修改方案` -> Router calls revise_plan -> Role revises in read-only mode
    await api('instruct', token, {
      requestId: 'r-rev-1',
      text: '@plan:router-plan 修改方案：补充压测指标',
    })
    await hub.drain()
    const afterRev = await api('plans/detail', token, { slug: 'router-plan' }, 'GET')
    assert.equal(afterRev.data.plan.bodyMarkdown, '# Revised Plan v2')
    assert.ok(afterRev.data.plan.version >= 2)
    const convAfterRev = await api('conversation', token, {}, 'GET')
    assert.equal(
      (convAfterRev.data.items as Array<{ planCard?: unknown }>).filter((i) => i.planCard).length,
      1,
      'only planning-mode role submission should emit a planCard in main session',
    )
  } finally {
    srv.close()
    await hub.close()
  }
})

test('createPlan in a planning ticket reuses bound drafting plan 1:1 (empty and partial) without orphan @plan:plan', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-reuse-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const observedPlanIds: number[] = []

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    const ctx = engine.ticketContext(card.ticketId)
    assert.ok(!('error' in ctx))
    const initialPlanId = ctx.planId!
    assert.equal(typeof initialPlanId, 'number')

    // First call: Role calls create_plan on top of pre-created placeholder `@plan:plan`
    const first = engine.createPlan!(card.ticketId, card.role, {
      title: 'Quote Selection Interaction',
      slug: 'quote-selection-interaction',
      summary: 'Draft v1',
      bodyMarkdown: '# Draft v1',
      steps: [{ stepKey: 'S1', title: 'Draft step 1', role: 'coder' }],
    })
    assert.equal(first.ok, true)
    if (first.ok) {
      assert.equal(first.planId, initialPlanId)
      assert.equal(first.slug, 'quote-selection-interaction')
      observedPlanIds.push(first.planId)
    }

    // Second call (simulates resume after partial draft): calling create_plan again while still drafting still reuses same planId
    const second = engine.createPlan!(card.ticketId, card.role, {
      title: 'Quote Selection Interaction Final',
      summary: 'Draft final',
      bodyMarkdown: '# Final Draft',
      steps: [
        { stepKey: 'S1', title: 'Step 1', role: 'coder' },
        { stepKey: 'S2', title: 'Step 2', role: 'coder', dependsOn: ['S1'] },
      ],
    })
    assert.equal(second.ok, true)
    if (second.ok) {
      assert.equal(second.planId, initialPlanId)
      observedPlanIds.push(second.planId)
    }

    const sub = engine.submitPlan!(card.ticketId, card.role)
    assert.equal(sub.ok, true)
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Plan ready' })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // Pure Chinese prompt triggers placeholder slug `plan` in eval.ts
    await api('instruct', token, { requestId: 'r-zh-plan-1', text: '/plan 帮我规划一个引用交互' })
    await hub.drain()

    const list = hub.listPlans({ includeArchived: true })
    assert.equal(list.length, 1, 'must not leave an orphan @plan:plan placeholder')
    assert.equal(list[0].slug, 'quote-selection-interaction')
    assert.equal(list[0].title, 'Quote Selection Interaction Final')
    assert.equal(list[0].stepCount, 2)
    assert.equal(list[0].status, 'pending_review')
    assert.equal(observedPlanIds.length, 2)
    assert.equal(observedPlanIds[0], list[0].id)
    assert.equal(observedPlanIds[1], list[0].id)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('hub restart auto-recovers interrupted planning Role session and reuses the same bound plan', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-restart-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [])

  let interruptedTicketId = ''
  let initialPlanId = 0

  // Hub 1: Role starts planning (sessionStarted sets role_session_active:<ticketId>) and is killed before finishing.
  const hangingRoleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    interruptedTicketId = card.ticketId
    const ctx = engine.ticketContext(card.ticketId)
    assert.ok(!('error' in ctx))
    initialPlanId = ctx.planId!
    engine.sessionStarted?.(card.ticketId, card.role, card)
    // Simulate mid-research partial progress written before process kill
    engine.updatePlan!(card.ticketId, card.role, { bodyMarkdown: '# Partial notes before kill' })
    // Intentionally never call sessionEnded or report -> simulates hard kill mid-turn!
  })

  const hub1 = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions: hangingRoleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-arch': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub1.users.add('alice', { admin: true })
  const { srv: srv1, api: api1 } = await startApiServer(hub1)
  try {
    await api1('instruct', token, {
      requestId: 'r-kill-plan-1',
      text: '/plan 帮我规划一个崩溃恢复方案',
    })
    await hub1.drain()
    assert.ok(interruptedTicketId)
    assert.ok(initialPlanId > 0)
    assert.equal(hub1.listPlans({ includeArchived: true }).length, 1)
    assert.equal(hub1.getPlan(initialPlanId)?.status, 'drafting')
  } finally {
    srv1.close()
    await hub1.close()
  }

  // Hub 2: Reopen on same dbPath -> reconcile() must automatically enqueue a recovery card for the interrupted planning ticket.
  const recoveredCards: RoleCard[] = []
  const resumedRoleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'recovery') {
      recoveredCards.push(card)
      const created = engine.createPlan!(card.ticketId, card.role, {
        title: 'Crash Recovery Plan',
        slug: 'crash-recovery-plan',
        summary: 'Resumed and finalized after restart',
        bodyMarkdown: '# Crash Recovery Plan\n\nCompleted after hub restart.',
        steps: [{ stepKey: 'S1', title: 'Implement recovery', role: 'coder' }],
      })
      assert.equal(created.ok, true)
      if (created.ok) assert.equal(created.planId, initialPlanId)
      const sub = engine.submitPlan!(card.ticketId, card.role)
      assert.equal(sub.ok, true)
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Recovered plan submitted',
      })
    }
  })

  const hub2 = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions: resumedRoleSessions,
    executor: new Runner({
      agents: { 'w-coder': agent, 'w-arch': agent },
      profiles: PROFILES,
      workRoot,
    }),
    roles: ROLES,
    now: () => (t += 1000),
  })
  try {
    await hub2.drain()
    assert.equal(recoveredCards.length, 1)
    assert.equal(recoveredCards[0].kind, 'recovery')
    assert.equal(recoveredCards[0].ticketId, interruptedTicketId)
    if (recoveredCards[0].kind === 'recovery') {
      assert.equal(recoveredCards[0].planId, initialPlanId)
      assert.equal(recoveredCards[0].reason, 'host_restarted')
    }

    const plans = hub2.listPlans({ includeArchived: true })
    assert.equal(
      plans.length,
      1,
      'must reuse the bound plan and leave 0 orphan plans after restart recovery',
    )
    assert.equal(plans[0].id, initialPlanId)
    assert.equal(plans[0].slug, 'crash-recovery-plan')
    assert.equal(plans[0].status, 'pending_review')
    assert.equal(plans[0].stepCount, 1)
  } finally {
    await hub2.close()
  }
})

test('deletePlan clears FK links, stops live planning ticket, blocks active execution plans, and works over HTTP', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-delete-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const waitingAgent = new ScriptedAgent(() => [
    { type: 'report', status: 'waiting', summary: 'Need input' },
  ])
  const runner = new Runner({
    agents: { 'w-coder': waitingAgent, 'w-arch': waitingAgent },
    profiles: PROFILES,
    workRoot,
  })
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' && engine.ticketMode?.(card.ticketId) === 'plan') {
      // Keep planning ticket open & drafting to test deleting a live drafting plan
      engine.sessionStarted?.(card.ticketId, card.role, card)
      return
    }
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step' })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const aliceToken = hub.users.add('alice', { admin: true })
  const bobToken = hub.users.add('bob', { admin: false })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. Create a live drafting plan via /plan (has planning_ticket_id FK link)
    await api('instruct', aliceToken, { requestId: 'r-del-draft', text: '/plan 空草稿测试删除' })
    await hub.drain()
    const draftPlans = hub.listPlans({ includeArchived: true })
    assert.equal(draftPlans.length, 1)
    const draftPlanId = draftPlans[0].id

    // Non-initiator non-admin cannot delete
    const forbidden = await api('plans/delete', bobToken, { planId: draftPlanId })
    assert.equal(forbidden.status, 403)

    // Initiator/admin deletes drafting plan -> clears FK, stops planning ticket, removes plan
    const delDraft = await api('plans/delete', aliceToken, { planId: draftPlanId })
    assert.equal(delDraft.status, 200)
    assert.equal(delDraft.data.deleted, true)
    assert.equal(delDraft.data.planId, draftPlanId)
    assert.equal(hub.listPlans({ includeArchived: true }).length, 0)

    // 2. Plan with active execution ticket cannot be deleted until cancelled
    const created = await api('plans/create', aliceToken, {
      title: 'Active Exec Plan',
      bodyMarkdown: '# Active',
      steps: [{ stepKey: 'S1', title: 'Run task', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const execPlanId = created.data.plan.id
    await api('plans/execute', aliceToken, { planId: execPlanId, mode: 'auto' })
    await hub.drain()

    const blocked = await api('plans/delete', aliceToken, { planId: execPlanId })
    assert.equal(blocked.status, 409)

    // Cancel with stopRunningTickets, then delete succeeds cleanly
    await api('plans/cancel', aliceToken, { planId: execPlanId, stopRunningTickets: true })
    const delCancelled = await api('plans/delete', aliceToken, { planId: execPlanId })
    assert.equal(delCancelled.status, 200)
    assert.equal(delCancelled.data.deleted, true)
    assert.equal(hub.listPlans({ includeArchived: true }).length, 0)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('conversation API hydrates planCard with live plan status and deleted flag', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-card-hydrate-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const waitingAgent = new ScriptedAgent(() => [
    { type: 'report', status: 'waiting', summary: 'Working on step' },
  ])
  const runner = new Runner({
    agents: { 'w-coder': waitingAgent, 'w-arch': waitingAgent },
    profiles: PROFILES,
    workRoot,
  })
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' && engine.ticketMode?.(card.ticketId) === 'plan') {
      engine.createPlan!(card.ticketId, card.role, {
        title: 'Live Sync Plan',
        slug: 'live-sync-plan',
        summary: 'Sync test',
        bodyMarkdown: '# Sync',
        steps: [{ stepKey: 'S1', title: 'Do work', role: 'coder' }],
      })
      engine.submitPlan!(card.ticketId, card.role)
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Plan ready' })
      return
    }
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step' })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    await api('instruct', token, { requestId: 'r-hydrate-1', text: '/plan Sync card status' })
    await hub.drain()

    const conv1 = await api('conversation', token, {}, 'GET')
    const card1 = (
      conv1.data.items as Array<{
        planCard?: {
          planId: number
          status: string
          deleted?: boolean
          emitted?: { status: string; version: number; stepCount: number }
        }
      }>
    ).find((i) => i.planCard?.planId)?.planCard
    assert.ok(card1)
    assert.equal(card1!.status, 'pending_review')
    assert.deepEqual(card1!.emitted, { status: 'pending_review', version: 1, stepCount: 1 })
    assert.equal(card1!.deleted, undefined)

    // Execute the plan -> conversation read must reflect live status (needs_attention / executing, not stale pending_review)
    await api('plans/execute', token, { planId: card1!.planId, mode: 'auto' })
    await hub.drain()

    const conv2 = await api('conversation', token, {}, 'GET')
    const card2 = (
      conv2.data.items as Array<{
        planCard?: { planId: number; status: string; deleted?: boolean; emitted?: unknown }
      }>
    ).find((i) => i.planCard?.planId === card1!.planId)?.planCard
    assert.ok(card2)
    assert.notEqual(card2!.status, 'pending_review')
    // The emitted snapshot keeps what the card said when it was written, so a
    // superseded card can render as history instead of a second live card.
    assert.deepEqual(card2!.emitted, card1!.emitted)

    // Cancel & delete -> conversation read marks planCard.deleted = true
    await api('plans/cancel', token, { planId: card1!.planId, stopRunningTickets: true })
    await api('plans/delete', token, { planId: card1!.planId })

    const conv3 = await api('conversation', token, {}, 'GET')
    const card3 = (
      conv3.data.items as Array<{
        planCard?: { planId: number; status: string; deleted?: boolean }
      }>
    ).find((i) => i.planCard?.planId === card1!.planId)?.planCard
    assert.ok(card3)
    assert.equal(card3!.deleted, true)
  } finally {
    srv.close()
    await hub.close()
  }
})

test("conversation API keeps a plan notice's emitted status and counts while status follows the live plan", async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-notice-emitted-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const readyAgent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Step done' },
  ])
  const runner = new Runner({
    agents: { 'w-coder': readyAgent, 'w-arch': readyAgent },
    profiles: PROFILES,
    workRoot,
  })
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step' })
    } else if (card.kind === 'worker_report') {
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Step done' })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 5000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  type Notice = {
    planId: number
    status: string
    completedTaskCount: number
    totalTaskCount: number
    emitted?: { status: string; completedTaskCount: number; totalTaskCount: number }
  }
  const noticeOf = async (planId: number): Promise<Notice | undefined> =>
    (
      (await api('conversation', token, {}, 'GET')).data.items as Array<{ planNotice?: Notice }>
    ).find((i) => i.planNotice?.planId === planId)?.planNotice

  try {
    const created = await api('plans/create', token, {
      title: 'Emitted Snapshot Plan',
      slug: 'emitted-snapshot',
      summary: 'Snapshot test',
      bodyMarkdown: '# Snapshot',
      steps: [{ stepKey: 'S1', title: 'Build', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number

    await api('plans/execute', token, { planId, mode: 'auto' })
    await hub.drain()

    const n1 = await noticeOf(planId)
    assert.ok(n1, 'the acceptance notice must reach main')
    assert.equal(n1!.status, 'pending_acceptance')
    assert.deepEqual(n1!.emitted, {
      status: 'pending_acceptance',
      completedTaskCount: 1,
      totalTaskCount: 1,
    })

    await api('plans/accept', token, { planId })

    const n2 = await noticeOf(planId)
    assert.ok(n2)
    assert.equal(n2!.status, 'completed')
    assert.deepEqual(n2!.emitted, n1!.emitted)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('completed plan generates and persists completionSummary, pins summary artifact, and synthesizes for legacy rows', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-summary-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const readyAgent = new ScriptedAgent(() => [
    {
      type: 'report',
      status: 'ready',
      summary: 'Implemented step cleanly with tests',
      deliverable: { title: 'Step Deliverable', body: 'All checks green.' },
    },
  ])
  const runner = new Runner({
    agents: { 'w-coder': readyAgent, 'w-arch': readyAgent },
    profiles: PROFILES,
    workRoot,
  })
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step' })
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      if (!('error' in rep)) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: rep.summary,
          deliverable: rep.deliverable,
        })
      }
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 5000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Completion Summary Test Plan',
      slug: 'summary-plan',
      summary: 'Verify completion report generation',
      bodyMarkdown: '# Original Design Doc',
      steps: [
        { stepKey: 'S1', title: 'Build core', role: 'coder' },
        { stepKey: 'S2', title: 'Add tests', role: 'coder', dependsOn: ['S1'] },
      ],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number

    await api('plans/execute', token, { planId, mode: 'auto' })
    await hub.drain()

    const detail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detail.status, 200)
    assert.equal(detail.data.plan.status, 'pending_acceptance')
    assert.ok(typeof detail.data.plan.completionSummary === 'string')
    assert.match(detail.data.plan.completionSummary, /结项总结 · Completion Summary Test Plan/)
    assert.match(detail.data.plan.completionSummary, /S1/)
    assert.match(detail.data.plan.completionSummary, /S2/)
    assert.match(detail.data.plan.completionSummary, /Implemented step cleanly with tests/)
    assert.equal(typeof detail.data.plan.completedAt, 'number')
    assert.equal(typeof detail.data.plan.durationMs, 'number')
    assert.ok(
      (detail.data.plan.artifacts as Array<{ title: string }>).some((a) =>
        a.title.startsWith('结项总结 ·'),
      ),
      'must include pinned completion summary artifact',
    )

    // Transitioning to pending_acceptance must NOT spam Main Session with extra planCard / acceptance messages
    const conv = await api('conversation', token, {}, 'GET')
    assert.equal(
      (conv.data.items as Array<{ text: string; planCard?: { planId: number } }>).some(
        (i) => i.planCard?.planId === planId || i.text.includes('请验收确认'),
      ),
      false,
      'must not emit redundant acceptance reminder card in main session',
    )

    // Accept plan -> status transitions to completed
    const accepted = await api('plans/accept', token, { planId })
    assert.equal(accepted.status, 200)
    assert.equal(accepted.data.plan.status, 'completed')

    // Export Markdown includes completion summary
    const exported = await api('plans/export', token, { planId, writeToProject: false })
    assert.equal(exported.status, 200)
    assert.match(exported.data.export.markdown, /结项总结 · Completion Summary Test Plan/)

    // Historical completed row with NULL completion_summary still synthesizes on the fly
    const rawDb = new DatabaseSync(dbPath)
    rawDb.prepare('UPDATE plan SET completion_summary = NULL WHERE id = ?').run(planId)
    rawDb.close()

    const legacyDetail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(legacyDetail.status, 200)
    assert.match(
      legacyDetail.data.plan.completionSummary,
      /结项总结 · Completion Summary Test Plan/,
    )
    assert.match(legacyDetail.data.plan.completionSummary, /Build core/)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('acceptance rework via @plan:<slug> auto-binds planId & project on host, injects full completed-step context, and returns to pending_acceptance', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-rework-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-plans-proj-rework-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000

  let reworkContexts: string[] = []
  let reworkProject: string | undefined
  let reworkPlanId: number | undefined

  const readyAgent = new ScriptedAgent(() => [
    {
      type: 'report',
      status: 'ready',
      summary: 'Built quote selection menu in uniform_selection_area.dart',
      deliverable: { title: 'Quote Selection Impl', body: 'Added contextMenuBuilder button.' },
    },
  ])
  const runner = new Runner({
    agents: { 'w-coder': readyAgent, 'w-arch': readyAgent },
    profiles: PROFILES,
    workRoot,
  })

  // Router deliberately omits planId and project on accept to verify host-enforced binding from `@plan:<slug>`!
  let routerEngine!: SessionEngine
  const forgetfulRouter: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  let runCount = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      runCount += 1
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      if (runCount >= 2) {
        // Rework ticket! Capture its injected context, project, and planId.
        reworkProject = ctx.project?.name
        reworkPlanId = ctx.planId
        reworkContexts = ctx.inputs.map((i) => i.text)
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: 'Fixed bubble visibility on desktop selection',
        })
        return
      }
      engine.spawn(card.ticketId, card.role, { prompt: 'Run step 1' })
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      if (!('error' in rep)) {
        await engine.report(card.ticketId, card.role, {
          status: 'ready',
          summary: rep.summary,
          deliverable: rep.deliverable,
        })
      }
    }
  })

  const projects: ProjectConfig[] = [
    { name: 'demo', kind: 'local', path: projDir, ownerRole: 'coder' },
  ]
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: forgetfulRouter,
    roleSessions,
    executor: runner,
    roles: ROLES,
    projects,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Quote Bubble Feature',
      slug: 'quote-bubble',
      project: 'demo',
      bodyMarkdown: '# Quote Bubble Blueprint\n\nShow floating quote button on selection.',
      steps: [{ stepKey: 'S1', title: 'Add selection button', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number

    // Execute step 1 -> finishes -> enters pending_acceptance
    await api('plans/execute', token, { planId, mode: 'auto' })
    await hub.drain()
    const beforeRework = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(beforeRework.data.plan.status, 'pending_acceptance')
    assert.equal(beforeRework.data.plan.totalTaskCount, 1)

    // User reports bug with `@plan:quote-bubble` (Router omits planId & project)
    await api('instruct', token, {
      requestId: 'r-rework-1',
      text: '@plan:quote-bubble 实际上没有展示气泡。',
    })
    await hub.drain()

    // Host must have auto-bound planId & project, and injected BOTH original blueprint AND completed step summary!
    assert.equal(reworkPlanId, planId)
    assert.equal(reworkProject, 'demo')
    const joinedContext = reworkContexts.join('\n')
    assert.match(joinedContext, /Quote Bubble Blueprint/)
    assert.match(joinedContext, /Built quote selection menu in uniform_selection_area\.dart/)

    // After rework finishes, plan has 2 tasks and is back in pending_acceptance without spamming planCards
    const afterRework = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(afterRework.data.plan.totalTaskCount, 2)
    assert.equal(afterRework.data.plan.completedTaskCount, 2)
    assert.equal(afterRework.data.plan.status, 'pending_acceptance')
    const convAfterRework = await api('conversation', token, {}, 'GET')
    assert.equal(
      (convAfterRework.data.items as Array<{ planCard?: unknown }>).filter((i) => i.planCard)
        .length,
      0,
      'rework completion must not emit extra planCard in main session',
    )

    // User clicks accept -> formally completed
    const accepted = await api('plans/accept', token, { planId })
    assert.equal(accepted.status, 200)
    assert.equal(accepted.data.plan.status, 'completed')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('work-mode roles register plan tools, can create separate drafting plans, and cannot mutate non-drafting plans', async () => {
  // 1. Extension-level tool registration check: both work and plan mode expose plan tools
  const dummyEngine = {
    ticketContext: () => ({ error: 'unused' }),
    readReport: () => ({ error: 'unused' }),
    spawn: () => ({ ok: false, error: 'unused' }),
    steer: () => ({ ok: false, error: 'unused' }),
    report: async () => ({ ok: true }),
    handback: () => ({ ok: true }),
  } as unknown as RoleEngine
  const workExt = roleExtension(ROLES[0], 'T-work', dummyEngine, { mode: 'work' })
  const planExt = roleExtension(ROLES[0], 'T-plan', dummyEngine, { mode: 'plan' })
  const workToolNames = (workExt.tools ?? []).map((t) => t.name)
  const planToolNames = (planExt.tools ?? []).map((t) => t.name)

  assert.ok(workToolNames.includes('read_plan'), 'work mode must retain read_plan')
  for (const name of [
    'create_plan',
    'update_plan',
    'set_plan_steps',
    'patch_plan_step',
    'submit_plan',
  ]) {
    assert.equal(workToolNames.includes(name), true, `work mode must register ${name}`)
    assert.equal(planToolNames.includes(name), true, `plan mode must register ${name}`)
  }

  // 2. Engine-level status gate check: work-mode execution ticket attempting to mutate its
  //    executing parent plan is rejected, while createPlan creates a separate drafting plan
  //    without modifying the executing plan or ticket.plan_id.
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-work-guard-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const mutationResults: Array<{ op: string; ok: boolean }> = []
  let readPlanSucceeded = false
  let createdSeparatePlanId: number | undefined
  let workTicketId: string | undefined

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    workTicketId = card.ticketId
    const readRes = engine.readPlan!(card.ticketId)
    readPlanSucceeded = !('error' in readRes)
    const createdSeparate = engine.createPlan!(card.ticketId, card.role, {
      title: 'Follow-up Discovery Plan',
      slug: 'follow-up-discovery',
      bodyMarkdown: '# Follow-up Draft',
    })
    assert.equal(createdSeparate.ok, true, 'work-mode role can create a separate drafting plan')
    if (createdSeparate.ok) createdSeparatePlanId = createdSeparate.planId
    mutationResults.push({
      op: 'updatePlan',
      ok: engine.updatePlan!(card.ticketId, card.role, { bodyMarkdown: '# Hijacked' }).ok,
    })
    mutationResults.push({
      op: 'setPlanSteps',
      ok: engine.setPlanSteps!(card.ticketId, card.role, {
        steps: [
          { stepKey: 'S1', title: 'Step 1', role: 'coder' },
          { stepKey: 'S2', title: 'Sneaky', role: 'coder' },
        ],
      }).ok,
    })
    mutationResults.push({
      op: 'patchPlanStep',
      ok: engine.patchPlanStep!(card.ticketId, card.role, {
        action: 'upsert',
        step: { stepKey: 'quote-reply-target', title: 'Sneaky unexpanded step', role: 'coder' },
      }).ok,
    })
    mutationResults.push({
      op: 'submitPlan',
      ok: engine.submitPlan!(card.ticketId, card.role).ok,
    })
    await engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary: 'Work done without mutating executing plan',
    })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Work Guard Plan',
      slug: 'work-guard',
      bodyMarkdown: '# Original Blueprint',
      steps: [{ stepKey: 'S1', title: 'Only Step', role: 'coder' }],
    })
    const planId = created.data.plan.id as number

    await api('plans/execute', token, { planId, mode: 'auto' })
    await hub.drain()

    assert.equal(readPlanSucceeded, true, 'work-mode role must still be able to read_plan')
    assert.equal(mutationResults.length, 4)
    for (const r of mutationResults) {
      assert.equal(
        r.ok,
        false,
        `work-mode role must not be allowed to mutate executing plan via ${r.op}`,
      )
    }

    const detail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detail.data.plan.stepCount, 1, 'plan_step count must remain unchanged')
    assert.equal(detail.data.plan.bodyMarkdown, '# Original Blueprint')
    assert.equal(
      detail.data.plan.status,
      'pending_acceptance',
      'plan must reach pending_acceptance cleanly',
    )

    assert.ok(createdSeparatePlanId && createdSeparatePlanId !== planId)
    const separateDetail = await api(
      'plans/detail',
      token,
      { planId: createdSeparatePlanId },
      'GET',
    )
    assert.equal(separateDetail.data.plan.status, 'drafting')
    assert.equal(separateDetail.data.plan.planningTicketId, workTicketId)
    assert.equal(
      hub.ticket(workTicketId!)?.planId,
      planId,
      'work ticket.plan_id must remain bound to parent plan, not overwritten',
    )
  } finally {
    srv.close()
    await hub.close()
  }
})

test('project_id: backfills legacy plan & ticket rows on openHub, follows id-based rename across plans/tickets/cron, and keeps snapshot on delete', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-project-id-p2-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-project-id-repo-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const projects: ProjectConfig[] = [
    { id: 'prj_aabbccddeeff', name: 'old-app', kind: 'local', path: projDir, ownerRole: 'coder' },
  ]
  const agent = new ScriptedAgent(() => [])
  const runner1 = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const roleSessions1 = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Done step' })
  })

  const hub1 = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions: roleSessions1,
    executor: runner1,
    roles: ROLES,
    projects,
    cron: [{ job: 'nightly', every_ms: 60_000, project: 'old-app', prompt: 'Check app' }],
    now: () => (t += 1000),
  })

  let planId = 0
  let execTicketId = ''
  try {
    const created = hub1.createPlan({
      title: 'Project ID Plan',
      slug: 'prj-id-plan',
      project: 'old-app',
      bodyMarkdown: '# Body',
      initiator: 'alice',
      steps: [{ stepKey: 'S1', title: 'Step 1', role: 'coder' }],
    })
    assert.equal(created.ok, true)
    if (!created.ok) return
    planId = created.plan.id
    assert.equal(created.plan.projectId, 'prj_aabbccddeeff')
    assert.equal(created.plan.project, 'old-app')

    const execRes = hub1.executePlan(planId, { mode: 'auto', by: { login: 'alice', admin: true } })
    assert.equal(execRes.ok, true)
    if (!execRes.ok) return
    execTicketId = execRes.result.createdTicketIds[0]
    await hub1.drain()

    const tv = hub1.ticket(execTicketId)!
    assert.equal(tv.projectId, 'prj_aabbccddeeff')
    assert.equal(tv.project, 'old-app')
  } finally {
    await hub1.close()
  }

  // Simulate legacy DB rows lacking project_id / placement.projectId before reopening
  const rawDb = new DatabaseSync(dbPath)
  rawDb.prepare('UPDATE plan SET project_id = NULL WHERE id = ?').run(planId)
  const rawPlacement = JSON.parse(
    (
      rawDb.prepare('SELECT placement FROM ticket WHERE id = ?').get(execTicketId) as {
        placement: string
      }
    ).placement,
  ) as Record<string, unknown>
  delete rawPlacement.projectId
  rawDb
    .prepare('UPDATE ticket SET placement = ? WHERE id = ?')
    .run(JSON.stringify(rawPlacement), execTicketId)
  rawDb.close()

  const runner2 = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const hub2 = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions: new ScriptedRoleSessions(async () => {}),
    executor: runner2,
    roles: ROLES,
    projects,
    cron: [{ job: 'nightly', every_ms: 60_000, project: 'old-app', prompt: 'Check app' }],
    now: () => (t += 1000),
  })

  try {
    // 1. Startup backfill restored project_id on plan and placement.projectId on ticket
    const backfilledPlan = hub2.getPlan(planId)!
    assert.equal(backfilledPlan.projectId, 'prj_aabbccddeeff')
    assert.equal(backfilledPlan.project, 'old-app')
    assert.equal(hub2.ticket(execTicketId)?.projectId, 'prj_aabbccddeeff')
    assert.equal(hub2.listPlans({ projectId: 'prj_aabbccddeeff', includeArchived: true }).length, 1)

    // 2. Rename by id WITHOUT passing `renamed` option -> plans, tickets, and cron all follow the new name
    hub2.setProjects('alice', [
      { id: 'prj_aabbccddeeff', name: 'new-app', kind: 'local', path: projDir, ownerRole: 'coder' },
    ])
    const renamedPlan = hub2.getPlan(planId)!
    assert.equal(renamedPlan.projectId, 'prj_aabbccddeeff')
    assert.equal(renamedPlan.project, 'new-app')
    assert.equal(hub2.ticket(execTicketId)?.projectId, 'prj_aabbccddeeff')
    assert.equal(hub2.ticket(execTicketId)?.project, 'new-app')
    assert.equal(hub2.cronJobs().find((j) => j.job === 'nightly')?.project, 'new-app')
    assert.equal(hub2.cronJobs().find((j) => j.job === 'nightly')?.projectId, 'prj_aabbccddeeff')

    // 3. Delete project -> historical plan and ticket still keep snapshot project name cleanly
    hub2.setProjects('alice', [])
    const afterDeletePlan = hub2.getPlan(planId)!
    assert.equal(afterDeletePlan.projectId, 'prj_aabbccddeeff')
    assert.equal(afterDeletePlan.project, 'new-app')
    assert.equal(hub2.ticket(execTicketId)?.project, 'new-app')
  } finally {
    await hub2.close()
  }
})

test('HTTP API: projects/save exposes id, renames by id without renameFrom, hydrates conversation planCard, and deletes by deleteId', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-project-id-http-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-project-id-http-repo-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    if (engine.ticketMode?.(card.ticketId) === 'plan') {
      engine.createPlan!(card.ticketId, card.role, {
        title: 'API Project ID Plan',
        slug: 'api-prj-id',
        bodyMarkdown: '# Body',
        steps: [{ stepKey: 'S1', title: 'Step 1', role: 'coder' }],
      })
      engine.submitPlan!(card.ticketId, card.role)
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Submitted plan' })
      return
    }
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Done' })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions,
    executor: runner,
    roles: ROLES,
    projects: [
      { id: 'prj_112233445566', name: 'api-old', kind: 'local', path: projDir, ownerRole: 'coder' },
    ],
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const listed = await api('projects', token, {}, 'GET')
    assert.equal(listed.status, 200)
    assert.equal(listed.data.projects[0].id, 'prj_112233445566')
    assert.equal(listed.data.projects[0].name, 'api-old')

    // Draft a plan bound to @api-old so Main Session gets a planCard
    await api('instruct', token, {
      requestId: 'r-api-prj-1',
      text: '/plan @api-old Plan with project id',
    })
    await hub.drain()

    const conv1 = await api('conversation', token, {}, 'GET')
    const card1 = (
      conv1.data.items as Array<{
        planCard?: { planId: number; projectId?: string; project?: string }
      }>
    ).find((i) => i.planCard?.planId)?.planCard
    assert.equal(card1?.projectId, 'prj_112233445566')
    assert.equal(card1?.project, 'api-old')

    // Rename by id WITHOUT passing renameFrom
    const renamed = await api('projects/save', token, {
      project: {
        id: 'prj_112233445566',
        name: 'api-new',
        kind: 'local',
        path: projDir,
        ownerRole: 'coder',
      },
    })
    assert.equal(renamed.status, 200)
    assert.equal(renamed.data.projects.length, 1)
    assert.equal(renamed.data.projects[0].id, 'prj_112233445566')
    assert.equal(renamed.data.projects[0].name, 'api-new')

    // Plans list, detail, and hydrated conversation planCard all reflect api-new
    const plansById = await api('plans', token, { projectId: 'prj_112233445566' }, 'GET')
    assert.equal(plansById.status, 200)
    assert.equal(plansById.data.plans.length, 1)
    assert.equal(plansById.data.plans[0].projectId, 'prj_112233445566')
    assert.equal(plansById.data.plans[0].project, 'api-new')

    const conv2 = await api('conversation', token, {}, 'GET')
    const card2 = (
      conv2.data.items as Array<{
        planCard?: { planId: number; projectId?: string; project?: string }
      }>
    ).find((i) => i.planCard?.planId === card1!.planId)?.planCard
    assert.equal(card2?.projectId, 'prj_112233445566')
    assert.equal(card2?.project, 'api-new')

    // Delete by deleteId
    const deleted = await api('projects/save', token, { deleteId: 'prj_112233445566' })
    assert.equal(deleted.status, 200)
    assert.equal(deleted.data.projects.length, 0)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('openStore / openHub migrates a pre-project_id SQLite plan table without throwing no such column: project_id', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-legacy-plan-schema-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-legacy-plan-repo-'))
  const dbPath = tempDbPath()

  // Seed an old SQLite DB whose `plan` table genuinely lacks `project_id`, `completion_summary`, `completed_at`.
  const legacyDb = new DatabaseSync(dbPath)
  legacyDb.exec(`
    CREATE TABLE plan (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      slug TEXT NOT NULL UNIQUE,
      title TEXT NOT NULL,
      summary TEXT NOT NULL DEFAULT '',
      body_markdown TEXT NOT NULL DEFAULT '',
      status INTEGER NOT NULL DEFAULT 0,
      project_name TEXT,
      author_role TEXT,
      planning_ticket_id TEXT,
      initiator TEXT NOT NULL,
      version INTEGER NOT NULL DEFAULT 1,
      sync_to_project_file INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      archived_at INTEGER
    );
    INSERT INTO plan (slug, title, summary, body_markdown, status, project_name, initiator, created_at, updated_at)
    VALUES ('legacy-plan', 'Legacy Plan', 'Old row', '# Body', 1, 'superagent', 'alice', 1700000000000, 1700000000000);
  `)
  legacyDb.close()

  const agent = new ScriptedAgent(() => [])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new ScriptedMainSession(),
    roleSessions: new ScriptedRoleSessions(async () => {}),
    executor: runner,
    roles: ROLES,
    projects: [
      {
        id: 'prj_legacy001122',
        name: 'superagent',
        kind: 'local',
        path: projDir,
        ownerRole: 'coder',
      },
    ],
  })

  try {
    const plan = hub.getPlan('legacy-plan')
    assert.ok(plan)
    assert.equal(plan.projectId, 'prj_legacy001122')
    assert.equal(plan.project, 'superagent')

    const verifyDb = new DatabaseSync(dbPath, { readOnly: true })
    const idx = verifyDb
      .prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'plan_project_id'")
      .get() as { name: string } | undefined
    verifyDb.close()
    assert.equal(idx?.name, 'plan_project_id')
  } finally {
    await hub.close()
  }
})

test('Main Session Inbox Phase 1: concurrent plans isolate step outputs to plan:<id>, silence intermediate steps & relay, and emit compact planNotice / exception taskCard to main', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-inbox-'))
  const projDir = mkdtempSync(join(tmpdir(), 'sa-plans-proj-inbox-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  let relayCalls = 0

  const longMarkdown = [
    '# Detailed Execution Report',
    '',
    'Completed the step and verified every module cleanly across the codebase.',
    '',
    '```ts',
    'export function example() { return 42 }',
    '```',
    '',
    'Second paragraph with lots of extra logs and verification output that must never flood the main session stream. '.repeat(
      4,
    ),
  ].join('\n')

  const agent = new ScriptedAgent((ctx) => {
    if (ctx.prompt.includes('blocked-step')) {
      return [
        {
          type: 'report',
          status: 'waiting',
          summary: `Need human decision on schema migration strategy.\n\n${'Extra background details for operator review. '.repeat(8)}`,
        },
      ]
    }
    return [
      {
        type: 'report',
        status: 'ready',
        summary: longMarkdown,
        deliverable: {
          title: 'Step Deliverable',
          body: longMarkdown,
          links: ['https://github.com/acme/repo/pull/99'],
        },
      },
    ]
  })
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })

  let routerEngine!: SessionEngine
  const relayTrackingRouter: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates)
        routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
      return []
    },
    async relay(card) {
      relayCalls += 1
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const ctx = engine.ticketContext(card.ticketId)
      assert.ok(!('error' in ctx))
      const isBlocked = ctx.inputs.some((i) => i.text.includes('blocked-step'))
      engine.spawn(card.ticketId, card.role, {
        prompt: isBlocked ? 'Run blocked-step' : 'Run normal step',
      })
    } else if (card.kind === 'worker_report') {
      const rep = engine.readReport(card.reportId)
      if (!('error' in rep)) {
        await engine.report(card.ticketId, card.role, {
          status: rep.status as 'ready' | 'waiting',
          summary: rep.summary,
          deliverable: rep.deliverable,
        })
      }
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: relayTrackingRouter,
    roleSessions,
    executor: runner,
    roles: ROLES,
    projects: [{ name: 'demo', kind: 'local', path: projDir, ownerRole: 'coder' }],
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const p1 = await api('plans/create', token, {
      title: 'Tracking Issues Plan',
      slug: 'tracking-issues',
      summary: 'Fix issue tracking pipeline end-to-end.',
      project: 'demo',
      bodyMarkdown: '# Plan A',
      steps: [
        { stepKey: 'S1', title: 'Step A1', role: 'coder' },
        { stepKey: 'S2', title: 'Step A2', role: 'coder', dependsOn: ['S1'] },
      ],
    })
    const p2 = await api('plans/create', token, {
      title: 'Result Status Plan',
      slug: 'result-status',
      summary: 'Normalize result status reporting.',
      project: 'demo',
      bodyMarkdown: '# Plan B',
      steps: [
        {
          stepKey: 'S1',
          title: 'Step B1',
          description: 'blocked-step needs confirmation',
          role: 'coder',
        },
      ],
    })
    const planIdA = p1.data.plan.id as number
    const planIdB = p2.data.plan.id as number

    await api('plans/execute', token, { planId: planIdA, mode: 'auto' })
    await api('plans/execute', token, { planId: planIdB, mode: 'auto' })
    await hub.drain()

    // Plan A completed -> pending_acceptance; Plan B blocked -> needs_attention
    const detailA = await api('plans/detail', token, { planId: planIdA }, 'GET')
    const detailB = await api('plans/detail', token, { planId: planIdB }, 'GET')
    assert.equal(detailA.data.plan.status, 'pending_acceptance')
    assert.equal(detailB.data.plan.status, 'needs_attention')

    // Intermediate normal steps of Plan A must NOT trigger Router relay (only Plan B's waiting exception may relay).
    assert.equal(
      relayCalls,
      1,
      'normal plan steps must skip Router relay; only waiting exception relays',
    )

    // Main session (`to: 'main'`) must have ZERO intermediate step bubbles from Plan A,
    // exactly 1 compact `planNotice` for Plan A completion, and 1 compact exception `taskCard` for Plan B.
    const mainConv = await api('conversation', token, { to: 'main' }, 'GET')
    const mainItems = mainConv.data.items as Array<{
      speaker: string
      to?: string
      text: string
      taskCard?: {
        planId?: number
        planSlug?: string
        stepKey?: string
        needsPerson?: boolean
        hasFullReport?: boolean
        summary: string
      }
      planNotice?: {
        planId: number
        slug: string
        status: string
        completedTaskCount: number
        totalTaskCount: number
      }
      uiLinks?: Array<{ kind: string }>
    }>
    const planARoleBubblesInMain = mainItems.filter(
      (i) => i.speaker === 'role' && i.taskCard?.planId === planIdA,
    )
    assert.equal(
      planARoleBubblesInMain.length,
      0,
      'Plan A intermediate steps must stay out of main',
    )

    const planANotices = mainItems.filter((i) => i.planNotice?.planId === planIdA)
    assert.equal(
      planANotices.length,
      1,
      'Plan A completion must emit exactly one planNotice in main',
    )
    assert.equal(planANotices[0].planNotice!.slug, 'tracking-issues')
    assert.equal(planANotices[0].planNotice!.status, 'pending_acceptance')
    assert.equal(planANotices[0].planNotice!.completedTaskCount, 2)
    assert.equal(planANotices[0].planNotice!.totalTaskCount, 2)
    assert.ok(planANotices[0].uiLinks?.some((l) => l.kind === 'open_plan'))

    const planBNoticesInMain = mainItems.filter((i) => i.taskCard?.planId === planIdB)
    assert.equal(
      planBNoticesInMain.length,
      1,
      'Plan B waiting step must emit one exception taskCard in main',
    )
    assert.equal(planBNoticesInMain[0].taskCard!.planSlug, 'result-status')
    assert.equal(planBNoticesInMain[0].taskCard!.stepKey, 'S1')
    assert.equal(planBNoticesInMain[0].taskCard!.needsPerson, true)
    assert.equal(planBNoticesInMain[0].taskCard!.hasFullReport, true)
    assert.ok(planBNoticesInMain[0].text.length <= 280, 'main exception card text must be compact')

    // Scoped plan streams (`to: 'plan:<id>'`) keep full verbatim outputs completely isolated from each other.
    const planAConv = await api('conversation', token, { to: `plan:${planIdA}` }, 'GET')
    const planAItems = planAConv.data.items as Array<{ speaker: string; text: string; to?: string }>
    assert.equal(planAItems.length, 2, 'Plan A stream holds both S1 and S2 full outputs')
    assert.ok(
      planAItems.every(
        (i) => i.to === `plan:${planIdA}` && i.text.includes('export function example()'),
      ),
    )

    const planBConv = await api('conversation', token, { to: `plan:${planIdB}` }, 'GET')
    const planBItems = planBConv.data.items as Array<{ speaker: string; text: string; to?: string }>
    assert.equal(planBItems.length, 1)
    assert.ok(planBItems[0].text.includes('Extra background details'))

    // Accepting Plan A live-hydrates planNotice status to `completed` in main.
    await api('plans/accept', token, { planId: planIdA })
    const mainAfterAccept = await api('conversation', token, { to: 'main' }, 'GET')
    const hydratedNotice = (mainAfterAccept.data.items as typeof mainItems).find(
      (i) => i.planNotice?.planId === planIdA,
    )?.planNotice
    assert.equal(hydratedNotice?.status, 'completed')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('adopt plan E2E: work-mode ticket creates and submits drafting plan with open_plan uiLinks, status gate blocks post-submit edits, then Router executes to completion', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-adopt-e2e-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'step done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = routerEngine.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        if (ctx.mentionedPlans?.length) {
          const mp = ctx.mentionedPlans[0]
          const exec = routerEngine.executePlan!({
            triggerId: c.triggerId,
            planRef: mp.slug,
            mode: 'auto',
          })
          assert.equal(exec.ok, true)
          continue
        }
        routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  let patrolTicketId: string | undefined
  let adoptedPlanId: number | undefined
  let postSubmitBlocked = false

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    const ctx = engine.ticketContext(card.ticketId)
    assert.ok(!('error' in ctx))
    if (!ctx.planId) {
      patrolTicketId = card.ticketId
      const created = engine.createPlan!(card.ticketId, card.role, {
        title: 'Patrol Remediation Plan',
        slug: 'patrol-remediation',
        summary: 'Adopt findings from patrol into plan library',
        bodyMarkdown: '# Patrol Findings\n\nInitial draft.',
      })
      assert.equal(created.ok, true)
      if (created.ok) adoptedPlanId = created.planId

      const up = engine.updatePlan!(card.ticketId, card.role, {
        planRef: 'patrol-remediation',
        bodyMarkdown: '# Patrol Findings\n\nUpdated with concrete steps.',
      })
      assert.equal(up.ok, true)

      const set = engine.setPlanSteps!(card.ticketId, card.role, {
        planRef: 'patrol-remediation',
        steps: [
          { stepKey: 'S1', title: 'Fix config drift', role: 'coder' },
          { stepKey: 'S2', title: 'Verify metrics', role: 'coder', dependsOn: ['S1'] },
        ],
      })
      assert.equal(set.ok, true)

      const patch = engine.patchPlanStep!(card.ticketId, card.role, {
        planRef: 'patrol-remediation',
        action: 'upsert',
        step: {
          stepKey: 'S2',
          title: 'Verify metrics and alerts',
          role: 'coder',
          dependsOn: ['S1'],
        },
      })
      assert.equal(patch.ok, true)

      const sub = engine.submitPlan!(card.ticketId, card.role, { planRef: 'patrol-remediation' })
      assert.equal(sub.ok, true)

      // Once pending_review, work-mode mutation must be rejected by the drafting status gate.
      const blocked = engine.updatePlan!(card.ticketId, card.role, {
        planRef: 'patrol-remediation',
        bodyMarkdown: '# Post-submit tamper',
      })
      postSubmitBlocked = !blocked.ok

      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: '巡检完成，已将修复方案纳入计划库 @plan:patrol-remediation，等待审批执行。',
      })
      return
    }
    // Plan execution step tickets complete directly.
    await engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary: `Executed ${card.ticketId}`,
    })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. User initiates a normal work-mode patrol ticket.
    await api('instruct', token, { requestId: 'r-patrol-1', text: '巡检线上配置并把修复计划入库' })
    await hub.drain()

    assert.ok(patrolTicketId)
    assert.ok(adoptedPlanId)
    assert.equal(postSubmitBlocked, true, 'post-submit work-mode mutation must be rejected')

    // Work ticket must NOT have ticket.plan_id overwritten.
    assert.equal(hub.ticket(patrolTicketId!)?.planId, undefined)

    // Plan is in pending_review with provenance linked to patrolTicketId.
    const detail = await api('plans/detail', token, { planId: adoptedPlanId }, 'GET')
    assert.equal(detail.data.plan.status, 'pending_review')
    assert.equal(detail.data.plan.planningTicketId, patrolTicketId)
    assert.equal(detail.data.plan.authorRole, 'coder')
    assert.equal(detail.data.plan.initiator, 'alice')
    assert.equal(detail.data.plan.stepCount, 2)

    // Conversation reply from work ticket promotes the submitted plan into a live planCard
    // (instead of an ended taskCard) and mirrors the report into plan:<id>'s conversation.
    const conv = await api('conversation', token, { to: 'main' }, 'GET')
    const roleEntry = (
      conv.data.items as Array<{
        speaker: string
        ticketId?: string
        taskCard?: unknown
        planCard?: { planId: number; slug: string; status: string }
        uiLinks?: Array<{ kind: string; label: string; payload: Record<string, unknown> }>
      }>
    ).find((i) => i.speaker === 'role' && i.ticketId === patrolTicketId)
    assert.ok(roleEntry, 'work ticket role reply must appear in conversation')
    assert.equal(
      roleEntry!.taskCard,
      undefined,
      'work ticket submitting a plan should render a live planCard, not an ended taskCard',
    )
    assert.equal(roleEntry!.planCard?.planId, adoptedPlanId)
    assert.equal(roleEntry!.planCard?.slug, 'patrol-remediation')
    assert.equal(roleEntry!.planCard?.status, 'pending_review')

    const planConv = await api('conversation', token, { to: `plan:${adoptedPlanId}` }, 'GET')
    const planConvItems = planConv.data.items as Array<{ speaker: string; ticketId?: string }>
    assert.ok(
      planConvItems.some((i) => i.speaker === 'role' && i.ticketId === patrolTicketId),
      'work ticket plan submission report must also appear in plan:<id> conversation',
    )

    // 2. Human reviews and tells Router to execute the adopted plan.
    await api('instruct', token, {
      requestId: 'r-patrol-exec',
      text: '@plan:patrol-remediation 批准执行',
    })
    await hub.drain()

    const afterExec = await api('plans/detail', token, { planId: adoptedPlanId }, 'GET')
    assert.equal(afterExec.data.plan.status, 'pending_acceptance')
    assert.equal(afterExec.data.plan.completedTaskCount, 2)
    assert.equal(afterExec.data.plan.totalTaskCount, 2)

    const accepted = await api('plans/accept', token, { planId: adoptedPlanId })
    assert.equal(accepted.data.plan.status, 'completed')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('adopt plan lifecycle isolation: deleting a work-created plan does not stop the live work ticket, and revisePlan spawns a fresh plan-mode ticket', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-adopt-iso-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = routerEngine.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        if (ctx.mentionedPlans?.length) {
          const rev = routerEngine.revisePlan!({
            triggerId: c.triggerId,
            planRef: ctx.mentionedPlans[0].slug,
            role: 'architect',
          })
          assert.equal(rev.ok, true)
          continue
        }
        routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  let workTicketId: string | undefined
  let draftPlanId: number | undefined
  let submittedPlanId: number | undefined
  let revisionTicketId: string | undefined

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    if (engine.ticketMode?.(card.ticketId) === 'plan') {
      revisionTicketId = card.ticketId
      const up = engine.updatePlan!(card.ticketId, card.role, {
        bodyMarkdown: '# Revised in dedicated plan ticket',
      })
      assert.equal(up.ok, true)
      const sub = engine.submitPlan!(card.ticketId, card.role)
      assert.equal(sub.ok, true)
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Revised plan ready',
      })
      return
    }
    workTicketId = card.ticketId
    const p1 = engine.createPlan!(card.ticketId, card.role, {
      title: 'Draft To Delete',
      slug: 'draft-to-delete',
      bodyMarkdown: '# Temp draft',
    })
    assert.equal(p1.ok, true)
    if (p1.ok) draftPlanId = p1.planId

    const p2 = engine.createPlan!(card.ticketId, card.role, {
      title: 'Work Submitted For Revise',
      slug: 'work-for-revise',
      bodyMarkdown: '# Original work plan',
    })
    assert.equal(p2.ok, true)
    if (p2.ok) submittedPlanId = p2.planId
    assert.equal(
      engine.submitPlan!(card.ticketId, card.role, { planRef: 'work-for-revise' }).ok,
      true,
    )

    // Keep the work ticket live in person/answer (waiting) so we can verify deletePlan does NOT stop it.
    await engine.report(card.ticketId, card.role, {
      status: 'waiting',
      summary: 'Waiting for user input on patrol',
    })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    await api('instruct', token, { requestId: 'r-iso-1', text: '巡检并生成草稿和待审方案' })
    await hub.drain()

    assert.ok(workTicketId)
    assert.ok(draftPlanId)
    assert.ok(submittedPlanId)
    assert.equal(hub.ticket(workTicketId!)?.phase, 'person/answer')

    // Deleting draftPlanId must NOT stop the live work ticket.
    const del = await api('plans/delete', token, { planId: draftPlanId })
    assert.equal(del.status, 200)
    assert.equal(
      hub.ticket(workTicketId!)?.phase,
      'person/answer',
      'deleting a work-created plan must not stop the work ticket',
    )

    // Revising submittedPlanId must spawn a fresh mode: 'plan' ticket instead of reopening workTicketId.
    await api('instruct', token, {
      requestId: 'r-iso-rev',
      text: '@plan:work-for-revise 请补充压测步骤',
    })
    await hub.drain()

    assert.ok(revisionTicketId, 'revisePlan must dispatch a dedicated plan-mode ticket')
    assert.notEqual(
      revisionTicketId,
      workTicketId,
      'revisePlan must not hijack/reopen the originating work ticket',
    )
    const revised = await api('plans/detail', token, { planId: submittedPlanId }, 'GET')
    assert.equal(revised.data.plan.bodyMarkdown, '# Revised in dedicated plan ticket')
    assert.equal(revised.data.plan.planningTicketId, revisionTicketId)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('Main Session Inbox Phase 2: plan-scoped instruct (to=plan:<id>) isolates person, router, and ad-hoc role output from main and emits conversation hub.changed over WS', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-p2-channel-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Ad-hoc plan check passed.' },
  ])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = routerEngine.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        if (ctx.text.includes('进度如何')) {
          routerEngine.reply(ctx.threadId, '当前计划正在执行中，已完成 0/1 步。')
          routerEngine.route([
            { triggerId: c.triggerId, decision: 'ignore', note: 'plan_status_replied' },
          ])
          continue
        }
        routerEngine.route([
          {
            triggerId: c.triggerId,
            decision: 'accept',
            role: 'coder',
            planId: ctx.mentionedPlans?.[0]?.id,
          },
        ])
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: '已完成计划内的补充核查，所有指标正常。',
      })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api, port } = await startApiServer(hub)
  const wsEvents: Array<{ kind: string; planId?: number; to?: string }> = []
  let ws: WebSocket | undefined

  try {
    ws = new WebSocket(`ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(token)}`)
    await new Promise<void>((resolve, reject) => {
      ws!.addEventListener('open', () => resolve(), { once: true })
      ws!.addEventListener('error', (err) => reject(err), { once: true })
    })
    ws.addEventListener('message', (ev) => {
      try {
        const msg = JSON.parse(String(ev.data)) as {
          event?: string
          kind?: string
          planId?: number
          to?: string
        }
        if (msg.event === 'hub.changed' && msg.kind) {
          wsEvents.push({ kind: msg.kind, planId: msg.planId, to: msg.to })
        }
      } catch {
        // ignore non-json
      }
    })
    const created = await api('plans/create', token, {
      title: 'Dedicated Channel Plan',
      slug: 'channel-plan',
      summary: 'Test plan-scoped conversation channel',
      bodyMarkdown: '# Channel Plan',
      steps: [{ stepKey: 'S1', title: 'Step 1', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number
    const planScope = `plan:${planId}`

    // 1. Status question inside Plan channel -> person + router reply stay strictly in plan:<planId>.
    const askStatus = await api('instruct', token, {
      requestId: 'p2-plan-status-1',
      text: '@plan:channel-plan 进度如何？',
      to: planScope,
    })
    assert.equal(askStatus.status, 200)
    await hub.drain()

    // 2. Ad-hoc follow-up task inside Plan channel -> role output stays strictly in plan:<planId>.
    const askFollowup = await api('instruct', token, {
      requestId: 'p2-plan-followup-1',
      text: '@plan:channel-plan 请顺便核查一下指标',
      to: planScope,
    })
    assert.equal(askFollowup.status, 200)
    await hub.drain()
    await new Promise((r) => setTimeout(r, 40))

    const planConv = await api('conversation', token, { to: planScope }, 'GET')
    const planItems = planConv.data.items as Array<{ speaker: string; text: string; to?: string }>
    assert.ok(planItems.some((i) => i.speaker === 'person' && i.text.includes('进度如何')))
    assert.ok(
      planItems.some((i) => i.speaker === 'router' && i.text.includes('当前计划正在执行中')),
    )
    assert.ok(planItems.some((i) => i.speaker === 'person' && i.text.includes('核查一下指标')))
    assert.ok(
      planItems.some((i) => i.speaker === 'role' && i.text.includes('已完成计划内的补充核查')),
    )
    assert.ok(planItems.every((i) => i.to === planScope))

    const mainConv = await api('conversation', token, { to: 'main' }, 'GET')
    const mainItems = mainConv.data.items as Array<{
      speaker: string
      text: string
      planNotice?: unknown
    }>
    assert.equal(
      mainItems.some(
        (i) =>
          i.text.includes('进度如何') ||
          i.text.includes('当前计划正在执行中') ||
          i.text.includes('已完成计划内的补充核查'),
      ),
      false,
      'plan-scoped messages and ad-hoc role outputs must not leak into main',
    )

    assert.ok(
      wsEvents.some((e) => e.kind === 'conversation' && e.to === planScope && e.planId === planId),
      `expected conversation hub.changed event for ${planScope}, got ${JSON.stringify(wsEvents)}`,
    )
  } finally {
    ws?.close()
    srv.close()
    await hub.close()
  }
})

test('Main Session prompts routed to a Plan appear in plan:<id> conversation and propagate to Router and Role context', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-main-to-plan-ctx-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'Step done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine
  const observedEvalRecent: Array<{
    text: string
    recent: Array<{ speaker: string; text: string }>
  }> = []
  const observedRoleInputs: Array<{ ticketId: string; mode: string; texts: string[] }> = []

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = routerEngine.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        observedEvalRecent.push({
          text: ctx.text,
          recent: (ctx.recentConversation ?? []).map((r) => ({ speaker: r.speaker, text: r.text })),
        })
        if (ctx.text.includes('修改方案补充验收标准')) {
          routerEngine.revisePlan!({ triggerId: c.triggerId, planRef: ctx.mentionedPlans![0].id })
          continue
        }
        routerEngine.route([
          {
            triggerId: c.triggerId,
            decision: 'accept',
            role: 'coder',
            planId: ctx.mentionedPlans?.[0]?.id,
          },
        ])
      }
      return []
    },
  }

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    const ctx = engine.ticketContext(card.ticketId)
    assert.ok(!('error' in ctx))
    observedRoleInputs.push({
      ticketId: card.ticketId,
      mode: ctx.mode === 'plan' ? 'plan' : 'work',
      texts: ctx.inputs.map((i) => i.text),
    })
    if (ctx.mode === 'plan' && ctx.planId) {
      engine.updatePlan!(card.ticketId, card.role, {
        planRef: ctx.planId,
        bodyMarkdown: '# Updated Plan with acceptance criteria',
      })
      engine.submitPlan!(card.ticketId, card.role, { planRef: ctx.planId })
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: '已按要求补充验收标准并提交待审。',
      })
      return
    }
    await engine.report(card.ticketId, card.role, {
      status: 'ready',
      summary: '已在方案频道内完成跟进核查。',
    })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api, port } = await startApiServer(hub)
  const wsEvents: Array<{ kind: string; planId?: number; to?: string }> = []
  let ws: WebSocket | undefined

  try {
    ws = new WebSocket(`ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(token)}`)
    await new Promise<void>((resolve, reject) => {
      ws!.addEventListener('open', () => resolve(), { once: true })
      ws!.addEventListener('error', (err) => reject(err), { once: true })
    })
    ws.addEventListener('message', (ev) => {
      try {
        const msg = JSON.parse(String(ev.data)) as {
          event?: string
          kind?: string
          planId?: number
          to?: string
        }
        if (msg.event === 'hub.changed' && msg.kind) {
          wsEvents.push({ kind: msg.kind, planId: msg.planId, to: msg.to })
        }
      } catch {
        // ignore non-json
      }
    })

    const created = await api('plans/create', token, {
      title: 'Context Continuity Plan',
      slug: 'ctx-plan',
      summary: 'Verify main-session prompts land in plan conversation & context',
      bodyMarkdown: '# Initial Plan',
      steps: [{ stepKey: 'S1', title: 'Step 1', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number
    const planScope = `plan:${planId}`

    // 1. User sends a plan revision prompt from Main Session (no `to` parameter).
    await api('instruct', token, {
      requestId: 'req-main-revise-1',
      text: '@plan:ctx-plan 修改方案补充验收标准',
    })
    await hub.drain()
    await new Promise((r) => setTimeout(r, 30))

    // Plan conversation must include BOTH the main-session person prompt AND the role reply in chronological order.
    const planConv1 = await api('conversation', token, { to: planScope }, 'GET')
    const items1 = planConv1.data.items as Array<{
      speaker: string
      text: string
      ticketId?: string
    }>
    const personIdx = items1.findIndex(
      (i) => i.speaker === 'person' && i.text.includes('修改方案补充验收标准'),
    )
    const roleIdx = items1.findIndex(
      (i) => i.speaker === 'role' && i.text.includes('已按要求补充验收标准'),
    )
    assert.ok(
      personIdx >= 0,
      `expected main-session person prompt in ${planScope}, got ${JSON.stringify(items1)}`,
    )
    assert.ok(
      roleIdx > personIdx,
      'role reply must follow the triggering person prompt in plan conversation',
    )
    assert.ok(
      wsEvents.some((e) => e.kind === 'conversation' && e.to === planScope && e.planId === planId),
      `expected hub.changed for ${planScope}`,
    )

    // 2. Follow-up sent inside the Plan channel (`to: plan:<id>`) must see the earlier main-session prompt + role reply
    // in Router's `evalContext.recentConversation`, and the spawned ad-hoc ticket's `ticketContext` must include
    // `## Recent Plan Conversation` with that earlier turn (without duplicating its own prompt).
    await api('instruct', token, {
      requestId: 'req-plan-followup-2',
      text: '@plan:ctx-plan 请再确认一下刚才补充的验收标准',
      to: planScope,
    })
    await hub.drain()

    const followupEval = observedEvalRecent.find((e) =>
      e.text.includes('请再确认一下刚才补充的验收标准'),
    )
    assert.ok(followupEval, 'expected evalContext for plan-channel follow-up')
    assert.ok(
      followupEval!.recent.some(
        (r) => r.speaker === 'person' && r.text.includes('修改方案补充验收标准'),
      ),
      `Router evalContext.recentConversation in plan channel must include earlier main-session prompt, got ${JSON.stringify(followupEval!.recent)}`,
    )
    assert.ok(
      followupEval!.recent.some(
        (r) => r.speaker === 'role' && r.text.includes('已按要求补充验收标准'),
      ),
      `Router evalContext.recentConversation in plan channel must include earlier role reply, got ${JSON.stringify(followupEval!.recent)}`,
    )

    const workRoleCtx = observedRoleInputs.find((r) => r.mode === 'work')
    assert.ok(workRoleCtx, 'expected ad-hoc work ticket under plan')
    assert.ok(
      workRoleCtx!.texts.some(
        (txt) =>
          txt.includes('## Recent Plan Conversation') && txt.includes('修改方案补充验收标准'),
      ),
      `Role ticketContext for plan ticket must include Recent Plan Conversation, got ${JSON.stringify(workRoleCtx!.texts)}`,
    )

    // No duplicate person entries in plan conversation when sent directly to planScope.
    const planConv2 = await api('conversation', token, { to: planScope }, 'GET')
    const items2 = planConv2.data.items as Array<{ speaker: string; text: string }>
    assert.equal(
      items2.filter(
        (i) => i.speaker === 'person' && i.text.includes('请再确认一下刚才补充的验收标准'),
      ).length,
      1,
      'plan-channel person message must appear exactly once',
    )
  } finally {
    ws?.close()
    srv.close()
    await hub.close()
  }
})

test('natural-language plan control: replying to a PlanCard or sending bare "开始吧" populates mentionedPlans/activePlans in evalContext and starts execution', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-nl-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'Step done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine

  const observedEvals: Array<{
    text: string
    mentionedPlans: Array<{ id: number; slug: string; status: string }>
    activePlans: Array<{ id: number; slug: string; status: string }>
  }> = []

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = routerEngine.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        observedEvals.push({
          text: ctx.text,
          mentionedPlans: (ctx.mentionedPlans ?? []).map((p) => ({
            id: p.id,
            slug: p.slug,
            status: p.status,
          })),
          activePlans: (ctx.activePlans ?? []).map((p) => ({
            id: p.id,
            slug: p.slug,
            status: p.status,
          })),
        })
        if (ctx.text === '查看当前状态') {
          routerEngine.reply(ctx.threadId, '已看到待确认计划')
          routerEngine.route([
            { triggerId: c.triggerId, decision: 'ignore', note: 'plan_status_replied' },
          ])
          continue
        }
        if (ctx.text === '开始吧' && ctx.mentionedPlans?.length) {
          const res = routerEngine.executePlan!({
            triggerId: c.triggerId,
            planRef: ctx.mentionedPlans[0].slug,
            mode: 'auto',
          })
          assert.equal(res.ok, true)
          continue
        }
        routerEngine.route([
          { triggerId: c.triggerId, decision: 'accept', role: 'coder', mode: 'plan' },
        ])
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  let planId: number | undefined
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    if (engine.ticketMode?.(card.ticketId) === 'plan') {
      const created = engine.createPlan!(card.ticketId, card.role, {
        title: 'Inbox 功能测试方案 3',
        slug: 'inbox-test-plan-3',
        summary: '端到端测试 inbox 计划',
        bodyMarkdown: '# Inbox Test Plan 3',
        steps: [{ stepKey: 's1', title: '执行测试', role: 'coder' }],
      })
      assert.equal(created.ok, true)
      if (created.ok) planId = created.planId
      assert.equal(engine.submitPlan!(card.ticketId, card.role).ok, true)
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: '计划已创建并提交审批：@plan:inbox-test-plan-3',
      })
      return
    }
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: '步骤执行完成' })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. Draft and submit plan -> creates a PlanCard message in main conversation.
    await api('instruct', token, {
      requestId: 'r-nl-draft',
      text: '再给我制定一个计划，测试一下 inbox',
      mode: 'plan',
    })
    await hub.drain()
    assert.ok(planId, 'plan should be created')

    const conv = await api('conversation', token, { to: 'main' }, 'GET')
    const planCardRow = (
      conv.data.items as Array<{ id: number; planCard?: { planId: number; slug: string } }>
    ).find((i) => i.planCard?.planId === planId)
    assert.ok(planCardRow, 'main conversation must contain the PlanCard message')

    // 2. Bare natural-language message with NO replyToId and NO @plan:<slug> still sees activePlans.
    await api('instruct', token, { requestId: 'r-nl-bare', text: '查看当前状态' })
    await hub.drain()
    const bareEval = observedEvals.find((e) => e.text === '查看当前状态')
    assert.ok(bareEval, 'expected evalContext for bare message')
    assert.equal(bareEval!.mentionedPlans.length, 0)
    assert.ok(
      bareEval!.activePlans.some(
        (p) => p.id === planId && p.slug === 'inbox-test-plan-3' && p.status === 'pending_review',
      ),
      `bare direct message must receive pending_review plan in activePlans, got ${JSON.stringify(bareEval!.activePlans)}`,
    )

    // 3. Replying "开始吧" with replyToId pointing to the PlanCard populates mentionedPlans + activePlans and starts execution.
    await api('instruct', token, {
      requestId: 'r-nl-reply',
      text: '开始吧',
      replyToId: planCardRow!.id,
    })
    await hub.drain()
    const replyEval = observedEvals.find((e) => e.text === '开始吧')
    assert.ok(replyEval, 'expected evalContext for PlanCard reply')
    assert.ok(
      replyEval!.mentionedPlans.some((p) => p.id === planId && p.slug === 'inbox-test-plan-3'),
      `replyToId pointing to a PlanCard must populate mentionedPlans, got ${JSON.stringify(replyEval!.mentionedPlans)}`,
    )
    assert.ok(
      replyEval!.activePlans.some((p) => p.id === planId),
      `PlanCard reply must also include activePlans, got ${JSON.stringify(replyEval!.activePlans)}`,
    )

    const detail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detail.data.plan.status, 'pending_acceptance')
    assert.equal(detail.data.plan.completedTaskCount, 1)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('executePlan ends lingering planningTicketId unless it belongs to another plan or has a pending question', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-exec-close-pt-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'Step done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const ctx = routerEngine.evalContext(c.triggerId)
        assert.ok(!('error' in ctx))
        if (ctx.text.includes('plan-mode')) {
          routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'architect' }])
        } else {
          routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
        }
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  let plan1Id = 0
  let plan1TicketId = ''
  let plan2Id = 0
  let plan2TicketId = ''
  let plan3Id = 0
  let plan3TicketId = ''
  let plan4Id = 0
  let plan4OtherTicketId = ''
  let phase = 'p1'

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    if (phase === 'p1') {
      // Legacy work-mode ticket left waiting without pending question
      plan1TicketId = card.ticketId
      const p = engine.createPlan!(card.ticketId, card.role, {
        title: 'Exec Closes Work PT',
        slug: 'exec-closes-work-pt',
        bodyMarkdown: '# Body',
        steps: [{ stepKey: 'S1', title: 'Run', role: 'coder' }],
      })
      assert.equal(p.ok, true)
      if (p.ok) plan1Id = p.planId
      assert.equal(engine.submitPlan!(card.ticketId, card.role).ok, true)
      await engine.report(card.ticketId, card.role, {
        status: 'waiting',
        summary: 'Approve plan card',
      })
      return
    }
    if (phase === 'p2') {
      // Legacy plan-mode ticket left waiting
      plan2TicketId = card.ticketId
      const p = engine.updatePlan!(card.ticketId, card.role, {
        title: 'Exec Closes PlanMode PT',
        slug: 'exec-closes-planmode-pt',
        bodyMarkdown: '# Body',
      })
      assert.equal(p.ok, true)
      const ps = engine.setPlanSteps!(card.ticketId, card.role, {
        steps: [{ stepKey: 'S1', title: 'Run', role: 'coder' }],
      })
      assert.equal(ps.ok, true)
      const sub = engine.submitPlan!(card.ticketId, card.role)
      assert.equal(sub.ok, true)
      if (sub.ok) plan2Id = sub.card.planId
      await engine.report(card.ticketId, card.role, { status: 'waiting', summary: 'Approve plan' })
      return
    }
    if (phase === 'p3') {
      // Work-mode ticket with an open human question must NOT be closed on executePlan
      plan3TicketId = card.ticketId
      const p = engine.createPlan!(card.ticketId, card.role, {
        title: 'Exec Keeps Work PT With Question',
        slug: 'exec-keeps-work-pt-q',
        bodyMarkdown: '# Body',
        steps: [{ stepKey: 'S1', title: 'Run', role: 'coder' }],
      })
      assert.equal(p.ok, true)
      if (p.ok) plan3Id = p.planId
      assert.equal(engine.submitPlan!(card.ticketId, card.role).ok, true)
      const q = engine.askUserQuestion!(card.ticketId, card.role, {
        questions: [{ prompt: 'Unrelated open question?', options: [{ key: 'A', label: 'Yes' }] }],
      })
      assert.equal(q.ok, true)
      return
    }
    if (phase === 'p4') {
      plan4OtherTicketId = card.ticketId
      await engine.report(card.ticketId, card.role, { status: 'waiting', summary: 'Hold open' })
      return
    }
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Step finished' })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. Work-mode planningTicketId in person/answer ends on executePlan
    await api('instruct', token, { requestId: 'r-exec-pt-1', text: 'draft work plan' })
    await hub.drain()
    assert.equal(hub.ticket(plan1TicketId)?.phase, 'person/answer')

    phase = 'step'
    const exec1 = await api('plans/execute', token, { planId: plan1Id, mode: 'auto' })
    assert.equal(exec1.status, 200)
    await hub.drain()
    assert.equal(hub.ticket(plan1TicketId)?.phase, 'ended')

    // 2. Plan-mode planningTicketId in person/answer ends on executePlan
    phase = 'p2'
    await api('instruct', token, {
      requestId: 'r-exec-pt-2',
      text: 'draft plan-mode plan',
      mode: 'plan',
    })
    await hub.drain()
    assert.equal(hub.ticket(plan2TicketId)?.phase, 'person/answer')

    phase = 'step'
    const exec2 = await api('plans/execute', token, { planId: plan2Id, mode: 'auto' })
    assert.equal(exec2.status, 200)
    await hub.drain()
    assert.equal(hub.ticket(plan2TicketId)?.phase, 'ended')

    // 3. Work-mode planningTicketId with a pending question stays open on executePlan
    phase = 'p3'
    await api('instruct', token, { requestId: 'r-exec-pt-3', text: 'draft work plan with q' })
    await hub.drain()
    assert.equal(hub.ticket(plan3TicketId)?.phase, 'person/answer')

    phase = 'step'
    const exec3 = await api('plans/execute', token, { planId: plan3Id, mode: 'auto' })
    assert.equal(exec3.status, 200)
    await hub.drain()
    assert.equal(hub.ticket(plan3TicketId)?.phase, 'person/answer')

    // 4. Ticket belonging to another plan is never ended when referenced as planningTicketId
    phase = 'p4'
    await api('instruct', token, { requestId: 'r-exec-pt-4', text: 'other plan ticket' })
    await hub.drain()
    assert.equal(hub.ticket(plan4OtherTicketId)?.phase, 'person/answer')

    const created4 = await api('plans/create', token, {
      title: 'Cross Plan Guard',
      slug: 'cross-plan-guard',
      bodyMarkdown: '# Body',
      steps: [{ stepKey: 'S1', title: 'Run', role: 'coder' }],
    })
    plan4Id = created4.data.plan.id
    const rawDb = new DatabaseSync(dbPath)
    rawDb.prepare('UPDATE ticket SET plan_id = ? WHERE id = ?').run(plan1Id, plan4OtherTicketId)
    rawDb
      .prepare('UPDATE plan SET planning_ticket_id = ? WHERE id = ?')
      .run(plan4OtherTicketId, plan4Id)
    rawDb.close()

    phase = 'step'
    const exec4 = await api('plans/execute', token, { planId: plan4Id, mode: 'auto' })
    assert.equal(exec4.status, 200)
    await hub.drain()
    assert.equal(hub.ticket(plan4OtherTicketId)?.phase, 'person/answer')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('acceptPlan ends a lingering legacy planningTicketId stuck in person/answer', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-plans-accept-close-pt-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'Step done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
      }
      return []
    },
    async relay(card) {
      const ctx = routerEngine.reportContext(card.reportId)
      if (!('error' in ctx)) routerEngine.deliver(card.reportId, ctx.summary ?? ctx.status)
    },
  }

  let planId = 0
  let planningTicketId = ''
  let firstDispatch = true
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind !== 'dispatch') return
    if (firstDispatch) {
      firstDispatch = false
      planningTicketId = card.ticketId
      const p = engine.createPlan!(card.ticketId, card.role, {
        title: 'Legacy Pending Acceptance Plan',
        slug: 'legacy-pending-acceptance',
        bodyMarkdown: '# Body',
        steps: [{ stepKey: 'S1', title: 'Run', role: 'coder' }],
      })
      assert.equal(p.ok, true)
      if (p.ok) planId = p.planId
      assert.equal(engine.submitPlan!(card.ticketId, card.role).ok, true)
      await engine.report(card.ticketId, card.role, {
        status: 'waiting',
        summary: 'Approve plan card',
      })
      return
    }
    await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Step done' })
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    await api('instruct', token, { requestId: 'r-acc-pt-1', text: 'draft legacy plan' })
    await hub.drain()
    assert.equal(hub.ticket(planningTicketId)?.phase, 'person/answer')

    // Execute, finish step, and simulate legacy DB where planningTicketId stayed in person/answer.
    const execRes = await api('plans/execute', token, { planId, mode: 'auto' })
    assert.equal(execRes.status, 200)
    await hub.drain()

    const rawDb = new DatabaseSync(dbPath)
    rawDb
      .prepare("UPDATE ticket SET ended = NULL, phase = 'person/answer' WHERE id = ?")
      .run(planningTicketId)
    rawDb.close()
    assert.equal(hub.ticket(planningTicketId)?.phase, 'person/answer')

    const acceptRes = await api('plans/accept', token, { planId })
    assert.equal(acceptRes.status, 200)
    assert.equal(acceptRes.data.plan.status, 'completed')
    assert.equal(hub.ticket(planningTicketId)?.phase, 'ended')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('plan ownership: non-owner non-admin receives 403 on plans/message, instruct plan:<id>, plans/export, and control export while owner, admin, and auto-sync succeed', async () => {
  const dbPath = tempDbPath()
  const projectDir = mkdtempSync(join(tmpdir(), 'sa-plan-own-proj-'))
  let t = 4_000_000

  const receivedCards: PlanCardEvent[] = []
  let askedOnce = false
  let planEngine: PlanEngine | undefined
  const planSessions: PlanSessions = {
    bind(e: PlanEngine) {
      planEngine = e
    },
    async send(card: PlanCardEvent) {
      receivedCards.push(card)
      if (!askedOnce && card.kind === 'human_message') {
        askedOnce = true
        planEngine!.askUserQuestion!(card.planId, {
          target: 'plan',
          whyBlocked: 'need owner decision',
          questions: [{ prompt: 'Proceed?', options: [{ key: 'A', label: 'Yes' }] }],
        })
      }
    },
  }

  let targetPlanId = 0
  let controlResults: { strict?: Record<string, unknown>; tiered?: Record<string, unknown> } = {}
  const routerSession = new ScriptedMainSession()
  routerSession.route = async (candidates) => {
    for (const c of candidates) {
      if (c.triggerId.includes('bob-control-trigger-1') && targetPlanId > 0) {
        hub.setControlConfirmMode('carol', 'strict')
        controlResults.strict = routerSession.engine.control!.plans(c.triggerId, {
          action: 'export',
          planRef: String(targetPlanId),
          writeToProject: true,
        })
        hub.setControlConfirmMode('carol', 'tiered')
        controlResults.tiered = routerSession.engine.control!.plans(c.triggerId, {
          action: 'export',
          planRef: String(targetPlanId),
          writeToProject: true,
        })
      }
    }
    return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'ignore' as const }))
  }

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({ agent, workRoot: mkdtempSync(join(tmpdir(), 'sa-plan-own-run-')) })

  const hub = openHub({
    dbPath,
    allowlist: ['alice', 'bob', 'carol'],
    projects: [{ name: 'acme/private', kind: 'local', path: projectDir }],
    sources: [],
    mainSession: routerSession,
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const attachmentsDir = hub.apiDeps.attachmentsDir!

  const aliceToken = hub.users.add('alice', { admin: false })
  const bobToken = hub.users.add('bob', { admin: false })
  const carolToken = hub.users.add('carol', { admin: true })
  const { srv, api } = await startApiServer(hub)

  // Minimal valid 1x1 PNG for attachment rejection verification
  const tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
  const sampleImage = [{ data: tinyPngBase64, mimeType: 'image/png', filename: 'probe.png' }]

  try {
    // 1. Alice (non-admin) creates a private plan (syncToProjectFile: false)
    const created = await api('plans/create', aliceToken, {
      title: 'Alice Private Plan',
      slug: 'alice-private-plan',
      project: 'acme/private',
      bodyMarkdown: '# Private Plan\n\nSensitive steps.',
      syncToProjectFile: false,
      steps: [{ stepKey: 'S1', title: 'Step 1', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number
    const exportedPath = join(projectDir, '.superagent', 'plans', 'alice-private-plan.md')
    assert.equal(existsSync(exportedPath), false)

    // Alice sends an initial message so PlanSession creates a pending human question
    const initMsg = await api('plans/message', aliceToken, {
      planId,
      text: 'alice init',
      requestId: 'alice-init-1',
    })
    assert.equal(initMsg.status, 200)
    await hub.drain()
    assert.equal(hub.listQuestions({ planId, status: 'pending' }).length, 1)

    const convBeforeBob = (
      (await api('conversation', aliceToken, { to: `plan:${planId}` }, 'GET')).data
        .items as unknown[]
    ).length
    const cardsBeforeBob = receivedCards.length

    // 2. Bob (non-owner, non-admin) is rejected with 403 on plans/message (even with images)
    const msgRes = await api('plans/message', bobToken, {
      planId,
      text: 'status check from bob',
      requestId: 'verify-msg-1',
      images: sampleImage,
    })
    assert.equal(msgRes.status, 403)
    assert.equal(existsSync(join(attachmentsDir, 'verify-msg-1')), false)

    // 3. Bob is rejected with 403 on instruct (to: "plan:<id>") (even with images)
    const instructRes = await api('instruct', bobToken, {
      to: `plan:${planId}`,
      text: 'instruct check from bob',
      requestId: 'verify-instruct-1',
      images: sampleImage,
    })
    assert.equal(instructRes.status, 403)
    assert.equal(existsSync(join(attachmentsDir, 'verify-instruct-1')), false)

    await hub.drain()
    // Zero side effects: no conversation entries, pending question intact, zero human_message cards from bob
    assert.equal(
      (
        (await api('conversation', aliceToken, { to: `plan:${planId}` }, 'GET')).data
          .items as unknown[]
      ).length,
      convBeforeBob,
    )
    assert.equal(hub.listQuestions({ planId, status: 'pending' }).length, 1)
    assert.equal(receivedCards.length, cardsBeforeBob)
    assert.equal(
      receivedCards.filter((c) => c.kind === 'human_message' && c.actor === 'bob').length,
      0,
    )

    // 4. Bob is rejected with 403 on plans/export (both writeToProject: false and true)
    const exportFalseRes = await api('plans/export', bobToken, { planId, writeToProject: false })
    assert.equal(exportFalseRes.status, 403)
    const exportTrueRes = await api('plans/export', bobToken, { planId, writeToProject: true })
    assert.equal(exportTrueRes.status, 403)
    assert.equal(existsSync(exportedPath), false)

    // 5. Control-engine export action rejects Bob with 403 without creating a proposal or writing to disk
    targetPlanId = planId
    controlResults = {}
    const triggerRes = await api('instruct', bobToken, {
      requestId: 'bob-control-trigger-1',
      text: 'control-export-probe',
    })
    assert.equal(triggerRes.status, 200)
    await hub.drain()
    assert.ok(controlResults.strict)
    assert.equal(controlResults.strict.ok, false)
    assert.equal(controlResults.strict.status, 403)
    assert.equal(controlResults.strict.code, 'FORBIDDEN')
    assert.equal(hub.listProposals().length, 0)
    assert.equal(existsSync(exportedPath), false)

    assert.ok(controlResults.tiered)
    assert.equal(controlResults.tiered.ok, false)
    assert.equal(controlResults.tiered.status, 403)
    assert.equal(controlResults.tiered.code, 'FORBIDDEN')
    assert.equal(existsSync(exportedPath), false)

    // 6. Nonexistent plan still returns 404 (not 403)
    assert.equal((await api('plans/message', bobToken, { planId: 99999, text: 'hi' })).status, 404)
    assert.equal((await api('instruct', bobToken, { to: 'plan:99999', text: 'hi' })).status, 404)
    assert.equal(
      (await api('plans/export', bobToken, { planId: 99999, writeToProject: false })).status,
      404,
    )

    // 7. Plan owner (alice, non-admin) succeeds with 200 on all three endpoints
    assert.equal(
      (
        await api('plans/message', aliceToken, {
          planId,
          text: 'owner msg',
          requestId: 'alice-msg-2',
        })
      ).status,
      200,
    )
    assert.equal(
      (
        await api('instruct', aliceToken, {
          to: `plan:${planId}`,
          text: 'owner instruct',
          requestId: 'alice-ins-2',
        })
      ).status,
      200,
    )
    const aliceExport = await api('plans/export', aliceToken, { planId, writeToProject: true })
    assert.equal(aliceExport.status, 200)
    assert.equal(existsSync(exportedPath), true)

    // 8. Admin (carol, non-owner) succeeds with 200 on all three endpoints
    assert.equal(
      (
        await api('plans/message', carolToken, {
          planId,
          text: 'admin msg',
          requestId: 'carol-msg-1',
        })
      ).status,
      200,
    )
    assert.equal(
      (
        await api('instruct', carolToken, {
          to: `plan:${planId}`,
          text: 'admin instruct',
          requestId: 'carol-ins-1',
        })
      ).status,
      200,
    )
    const carolExport = await api('plans/export', carolToken, { planId, writeToProject: true })
    assert.equal(carolExport.status, 200)

    // 9. Internal auto-sync on create & update writes .superagent/plans/<slug>.md without permission errors
    const syncedCreate = await api('plans/create', aliceToken, {
      title: 'Alice Synced Plan',
      slug: 'alice-synced-plan',
      project: 'acme/private',
      bodyMarkdown: '# Synced v1',
      syncToProjectFile: true,
    })
    assert.equal(syncedCreate.status, 200)
    const syncedPath = join(projectDir, '.superagent', 'plans', 'alice-synced-plan.md')
    assert.equal(existsSync(syncedPath), true)
    assert.match(readFileSync(syncedPath, 'utf8'), /# Synced v1/)

    const syncedUpdate = await api('plans/update', aliceToken, {
      planId: syncedCreate.data.plan.id,
      bodyMarkdown: '# Synced v2',
    })
    assert.equal(syncedUpdate.status, 200)
    assert.match(readFileSync(syncedPath, 'utf8'), /# Synced v2/)
  } finally {
    srv.close()
    await hub.close()
  }
})

function captureSql<T>(db: Db, fn: () => T): { result: T; sqls: string[] } {
  const sqls: string[] = []
  const orig = db.prepare.bind(db)
  const wrapped = ((sql: string) => {
    sqls.push(sql)
    return orig(sql)
  }) as Db['prepare']
  db.prepare = wrapped
  try {
    const result = fn()
    return { result, sqls }
  } finally {
    db.prepare = orig
  }
}

test('computePlanStatusCode runs constant O(1) SQLite queries regardless of execution ticket count', () => {
  const now = 1_700_000_000_000

  function measure(opts: { count: number; rolePlaced: boolean; allEndedOrArchived?: boolean }): {
    result: ReturnType<typeof computePlanStatusCode>
    sqlCount: number
  } {
    const db = openStore(':memory:')
    try {
      const c = { db, now: () => now }
      const planId = Number(
        db
          .prepare(
            "INSERT INTO plan (slug, title, initiator, status, created_at, updated_at) VALUES ('p-bench', 'Bench', 'alice', ?, ?, ?)",
          )
          .run(PLAN_STATUS_CODE.executing, now, now).lastInsertRowid,
      )
      for (let i = 0; i < opts.count; i++) {
        const tid = `T-${i}`
        const stepId = Number(
          db
            .prepare(
              'INSERT INTO plan_step (plan_id, step_key, sort_order, title, ticket_id) VALUES (?, ?, ?, ?, ?)',
            )
            .run(planId, `S-${i}`, i, `Step ${i}`, tid).lastInsertRowid,
        )
        const placement = JSON.stringify({
          capability: 'default',
          dataClass: 'internal',
          initiator: 'alice',
          source: 'cli',
          ...(opts.rolePlaced ? { role: 'coder' } : {}),
        })
        const ended =
          opts.allEndedOrArchived && i % 2 === 0 ? JSON.stringify({ reason: 'done' }) : null
        const archived =
          opts.allEndedOrArchived && i % 2 === 1
            ? JSON.stringify({ by: 'alice', at: now + 10 })
            : null
        db.prepare(
          `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, plan_step_id, created_at)
           VALUES (?, ?, '{}', '{}', '[]', ?, ?, ?, ?, ?, ?)`,
        ).run(tid, tid, ended, archived, placement, planId, stepId, now + i)
      }
      const { result, sqls } = captureSql(db, () => computePlanStatusCode(c, planId))
      return { result, sqlCount: sqls.length }
    } finally {
      db.close()
    }
  }

  for (const rolePlaced of [true, false]) {
    const small = measure({ count: 5, rolePlaced })
    const large = measure({ count: 100, rolePlaced })
    assert.equal(small.result, PLAN_STATUS_CODE.executing)
    assert.equal(large.result, PLAN_STATUS_CODE.executing)
    assert.equal(
      large.sqlCount,
      small.sqlCount,
      `expected constant SQL count for ${rolePlaced ? 'role-placed' : 'non-role'} tickets`,
    )
    assert.ok(large.sqlCount <= 20, `expected O(1) SQL count <= 20, got ${large.sqlCount}`)
  }

  const endedSmall = measure({ count: 5, rolePlaced: true, allEndedOrArchived: true })
  const endedLarge = measure({ count: 100, rolePlaced: true, allEndedOrArchived: true })
  assert.equal(endedSmall.result, PLAN_STATUS_CODE.pending_acceptance)
  assert.equal(endedLarge.result, PLAN_STATUS_CODE.pending_acceptance)
  assert.equal(endedLarge.sqlCount, endedSmall.sqlCount)
  assert.ok(
    endedLarge.sqlCount <= 5,
    `expected zero-preload fast path <= 5, got ${endedLarge.sqlCount}`,
  )
})

test('computePlanStatusCode preserves exact status parity across ticket types and lifecycle states', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const c = { db, now: () => now }

  function createPlan(
    slug: string,
    status: number,
    planningTicketId: string | null = null,
  ): number {
    return Number(
      db
        .prepare(
          `INSERT INTO plan (slug, title, initiator, status, planning_ticket_id, created_at, updated_at)
           VALUES (?, ?, 'alice', ?, ?, ?, ?)`,
        )
        .run(slug, slug, status, planningTicketId, now, now).lastInsertRowid,
    )
  }

  function addStep(
    planId: number,
    key: string,
    sortOrder: number,
    ticketId: string | null = null,
  ): number {
    return Number(
      db
        .prepare(
          'INSERT INTO plan_step (plan_id, step_key, sort_order, title, ticket_id) VALUES (?, ?, ?, ?, ?)',
        )
        .run(planId, key, sortOrder, key, ticketId).lastInsertRowid,
    )
  }

  function addTicket(opts: {
    id: string
    planId: number
    stepId?: number | null
    role?: string
    mode?: string
    longLived?: boolean
    ended?: boolean
    archived?: boolean
  }): void {
    db.prepare(
      `INSERT INTO ticket (id, short_name, mandate, channel, follows, ended, archived, placement, plan_id, plan_step_id, created_at)
       VALUES (?, ?, ?, '{}', '[]', ?, ?, ?, ?, ?, ?)`,
    ).run(
      opts.id,
      opts.id,
      JSON.stringify({
        triggerId: `tr-${opts.id}`,
        ...(opts.longLived ? { longLived: true } : {}),
      }),
      opts.ended ? JSON.stringify({ reason: 'done' }) : null,
      opts.archived ? JSON.stringify({ by: 'alice', at: now + 5 }) : null,
      JSON.stringify({
        capability: 'default',
        dataClass: 'internal',
        initiator: 'alice',
        source: 'cli',
        ...(opts.role ? { role: opts.role } : {}),
        ...(opts.mode ? { mode: opts.mode } : {}),
      }),
      opts.planId,
      opts.stepId ?? null,
      now,
    )
  }

  function addAssignmentAndReport(opts: {
    ticketId: string
    assignmentId: string
    reportStatus?: string
    setRoleFinalReport?: boolean
  }): number {
    db.prepare(
      `INSERT INTO assignment (id, ticket_id, status, role, prompt, context, accepted, attempt, created_at)
       VALUES (?, ?, 'ended', 'work', 'do work', '[]', 1, 1, ?)`,
    ).run(opts.assignmentId, opts.ticketId, now)
    const reportId = Number(
      db
        .prepare(
          'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
        )
        .run(opts.ticketId, opts.assignmentId, opts.reportStatus ?? 'ready', '{}', now + 1)
        .lastInsertRowid,
    )
    if (opts.setRoleFinalReport) {
      setState(db, `role_final_report:${opts.ticketId}`, String(reportId))
    }
    return reportId
  }

  try {
    // 1. drafting: active planning ticket -> drafting; stopped planning ticket -> needs_attention
    const draftPlanId = createPlan('p-draft', PLAN_STATUS_CODE.drafting, 'T-plan-draft')
    addTicket({ id: 'T-plan-draft', planId: draftPlanId, role: 'architect', mode: 'plan' })
    setState(db, 'role_session_active:T-plan-draft', '1')
    assert.equal(computePlanStatusCode(c, draftPlanId), PLAN_STATUS_CODE.drafting)
    setState(db, 'ticket_stopped:T-plan-draft', '1')
    assert.equal(computePlanStatusCode(c, draftPlanId), PLAN_STATUS_CODE.needs_attention)

    // 2. pending_review: all live execution tickets (role + non-role) are in backlog
    const backlogPlanId = createPlan('p-backlog', PLAN_STATUS_CODE.pending_review)
    const bStep1 = addStep(backlogPlanId, 'B1', 0, 'T-b1')
    const bStep2 = addStep(backlogPlanId, 'B2', 1, 'T-b2')
    addTicket({ id: 'T-b1', planId: backlogPlanId, stepId: bStep1, role: 'coder' })
    addTicket({ id: 'T-b2', planId: backlogPlanId, stepId: bStep2 })
    setState(db, 'ticket_backlog:T-b1', '1')
    setState(db, 'ticket_backlog:T-b2', '1')
    assert.equal(computePlanStatusCode(c, backlogPlanId), PLAN_STATUS_CODE.pending_review)

    // A backlog ticket that needs person attention flips the plan to needs_attention
    setState(db, 'ticket_stopped:T-b1', '1')
    assert.equal(computePlanStatusCode(c, backlogPlanId), PLAN_STATUS_CODE.needs_attention)

    // 3. executing + long-lived ready reports: longLived must resolve 'ready' to 'idle', not person/review
    const longLivedPlanId = createPlan('p-long-lived', PLAN_STATUS_CODE.executing)
    const llStep1 = addStep(longLivedPlanId, 'L1', 0, 'T-ll-nonrole')
    const llStep2 = addStep(longLivedPlanId, 'L2', 1, 'T-ll-role')
    addTicket({ id: 'T-ll-nonrole', planId: longLivedPlanId, stepId: llStep1, longLived: true })
    addTicket({
      id: 'T-ll-role',
      planId: longLivedPlanId,
      stepId: llStep2,
      role: 'coder',
      longLived: true,
    })
    addAssignmentAndReport({ ticketId: 'T-ll-nonrole', assignmentId: 'A-ll-nonrole' })
    addAssignmentAndReport({
      ticketId: 'T-ll-role',
      assignmentId: 'A-ll-role',
      setRoleFinalReport: true,
    })
    assert.equal(computePlanStatusCode(c, longLivedPlanId), PLAN_STATUS_CODE.executing)

    // 4. needs_attention: non-long-lived non-role ticket with ready report -> person/review
    const attnNonRolePlanId = createPlan('p-attn-nonrole', PLAN_STATUS_CODE.executing)
    const anStep = addStep(attnNonRolePlanId, 'AN1', 0, 'T-an1')
    addTicket({ id: 'T-an1', planId: attnNonRolePlanId, stepId: anStep })
    addAssignmentAndReport({ ticketId: 'T-an1', assignmentId: 'A-an1' })
    assert.equal(computePlanStatusCode(c, attnNonRolePlanId), PLAN_STATUS_CODE.needs_attention)

    // 5. needs_attention: role-placed ticket with role_session_failed -> person/failed
    const attnRolePlanId = createPlan('p-attn-role', PLAN_STATUS_CODE.executing)
    const arStep = addStep(attnRolePlanId, 'AR1', 0, 'T-ar1')
    addTicket({ id: 'T-ar1', planId: attnRolePlanId, stepId: arStep, role: 'coder' })
    setState(db, 'role_session_failed:T-ar1', '1')
    assert.equal(computePlanStatusCode(c, attnRolePlanId), PLAN_STATUS_CODE.needs_attention)

    // 6. pending_acceptance vs executing (with unexpanded step) vs completed
    const donePlanId = createPlan('p-done', PLAN_STATUS_CODE.executing)
    const dStep1 = addStep(donePlanId, 'D1', 0, 'T-d1')
    const dStep2 = addStep(donePlanId, 'D2', 1, 'T-d2')
    addTicket({ id: 'T-d1', planId: donePlanId, stepId: dStep1, ended: true })
    addTicket({ id: 'T-d2', planId: donePlanId, stepId: dStep2, archived: true })
    // With an extra unexpanded step, all expanded tickets ended still stays executing
    const dStep3 = addStep(donePlanId, 'D3', 2, null)
    assert.equal(computePlanStatusCode(c, donePlanId), PLAN_STATUS_CODE.executing)
    // Once no unexpanded steps remain, transitions to pending_acceptance
    db.prepare('DELETE FROM plan_step WHERE id = ?').run(dStep3)
    assert.equal(computePlanStatusCode(c, donePlanId), PLAN_STATUS_CODE.pending_acceptance)
    // Already-completed plan stays completed when all tickets are ended/archived
    db.prepare('UPDATE plan SET status = ? WHERE id = ?').run(
      PLAN_STATUS_CODE.completed,
      donePlanId,
    )
    assert.equal(computePlanStatusCode(c, donePlanId), PLAN_STATUS_CODE.completed)

    // 7. Regression: computePlanStatusCode scopes latest-assignment queries to live ticket IDs
    // even when many unrelated historical ended tickets/assignments exist.
    for (let i = 0; i < 60; i++) {
      const hid = `T-hist-${i}`
      addTicket({ id: hid, planId: donePlanId, ended: true })
      addAssignmentAndReport({ ticketId: hid, assignmentId: `A-hist-${i}` })
    }
    const origPrepare = db.prepare.bind(db)
    const latestAssignmentSql: string[] = []
    db.prepare = ((sql: string) => {
      if (
        (sql.includes('FROM ticket_summary') && sql.includes('JOIN assignment')) ||
        (sql.includes('ROW_NUMBER()') && sql.includes('FROM assignment'))
      ) {
        latestAssignmentSql.push(sql)
      }
      return origPrepare(sql)
    }) as typeof db.prepare
    try {
      assert.equal(computePlanStatusCode(c, attnNonRolePlanId), PLAN_STATUS_CODE.needs_attention)
    } finally {
      db.prepare = origPrepare
    }
    assert.equal(latestAssignmentSql.length, 1)
    assert.match(latestAssignmentSql[0]!, /WHERE (?:s\.)?ticket_id IN \(/)
  } finally {
    db.close()
  }
})

test('publishPlanArtifact persists multi-repo diffTargets, aggregates onto PlanDetailView, and emits open_diff uiLinks on pending_acceptance', async (t) => {
  const repoA = mkdtempSync(join(tmpdir(), 'sa-plan-diff-a-'))
  const repoB = mkdtempSync(join(tmpdir(), 'sa-plan-diff-b-'))
  const nonGit = mkdtempSync(join(tmpdir(), 'sa-plan-diff-nongit-'))
  t.after(() => {
    rmSync(repoA, { recursive: true, force: true })
    rmSync(repoB, { recursive: true, force: true })
    rmSync(nonGit, { recursive: true, force: true })
  })
  const gitEnv = {
    ...process.env,
    GIT_AUTHOR_NAME: 'Test',
    GIT_AUTHOR_EMAIL: 'test@example.com',
    GIT_COMMITTER_NAME: 'Test',
    GIT_COMMITTER_EMAIL: 'test@example.com',
  }
  for (const dir of [repoA, repoB]) {
    execFileSync('git', ['init', '-b', 'main'], { cwd: dir, stdio: 'pipe', env: gitEnv })
    writeFileSync(join(dir, 'index.ts'), 'export const a = 1\n')
    execFileSync('git', ['add', '.'], { cwd: dir, stdio: 'pipe', env: gitEnv })
    execFileSync('git', ['commit', '-m', 'init'], { cwd: dir, stdio: 'pipe', env: gitEnv })
  }
  const realA = realpathSync(repoA)
  const realB = realpathSync(repoB)

  const db = openStore(tempDbPath())
  t.after(() => db.close())
  const now = 1_700_000_000_000
  const c = {
    db,
    now: () => now,
    projects: [],
    roles: ROLES,
    settings: { workers: [], roles: [] },
    allowlist: ['alice'],
  } as unknown as Parameters<typeof createPlan>[0]

  const created = createPlan(c, {
    title: 'Multi-repo Feature',
    slug: 'multi-repo-feature',
    initiator: 'alice',
    status: 'pending_review',
    steps: [{ stepKey: 'S1', title: 'Implement changes' }],
  })
  assert.equal(created.ok, true)
  const planId = created.plan.id
  db.prepare('UPDATE plan SET status = ? WHERE id = ?').run(PLAN_STATUS_CODE.executing, planId)

  // Invalid non-git repoPath is rejected
  const bad = await publishPlanArtifact(c, planId, {
    kind: 'diff',
    diffs: [{ repoPath: nonGit, scope: 'compare', sourceRef: 'feat', targetRef: 'main' }],
  })
  assert.equal(bad.ok, false)

  // Multi-repo diff artifact persists diffTargets in meta_json
  const pub1 = await publishPlanArtifact(c, planId, {
    kind: 'diff',
    title: 'Cross-repo diff',
    diffs: [
      {
        label: 'Repo A',
        repoPath: repoA,
        scope: 'compare',
        sourceRef: 'feat/a',
        targetRef: 'main',
        compareMode: 'three-dot',
      },
      {
        label: 'Repo B',
        repoPath: repoB,
        scope: 'compare',
        sourceRef: 'feat/b',
        targetRef: 'main',
        compareMode: 'two-dot',
      },
    ],
  })
  assert.equal(pub1.ok, true)
  assert.equal(pub1.artifact.kind, 'diff')
  assert.equal(pub1.artifact.diffTargets?.length, 2)
  assert.equal(pub1.artifact.diffTargets?.[0].repoPath, realA)
  assert.equal(pub1.artifact.diffTargets?.[1].repoPath, realB)

  // Duplicate target in a second artifact is deduplicated on getPlanDetail().diffTargets
  const pub2 = await publishPlanArtifact(c, planId, {
    key: 'diff-dup',
    diffs: [
      {
        label: 'Repo A',
        repoPath: repoA,
        scope: 'compare',
        sourceRef: 'feat/a',
        targetRef: 'main',
        compareMode: 'three-dot',
      },
    ],
  })
  assert.equal(pub2.ok, true)

  const detail = getPlanDetail(c, planId)
  assert.ok(detail)
  assert.equal(detail.diffTargets?.length, 2)
  assert.deepEqual(
    detail.diffTargets?.map((d) => d.repoPath),
    [realA, realB],
  )

  // Transitioning to pending_acceptance emits an open_diff UiActionLink with targets + planId
  const accepted = completePlanForAcceptance(c, planId, { completionSummary: 'Ready for review' })
  assert.equal(accepted.ok, true)
  const convRows = db.prepare('SELECT body FROM conversation ORDER BY id').all() as {
    body: string
  }[]
  const noticeMsg = convRows
    .map(
      (r) =>
        JSON.parse(r.body) as { uiLinks?: { kind: string; payload: Record<string, unknown> }[] },
    )
    .find((m) => m.uiLinks?.some((l) => l.kind === 'open_diff'))
  assert.ok(noticeMsg, 'expected conversation notice with open_diff uiLink')
  const openDiffLink = noticeMsg.uiLinks!.find((l) => l.kind === 'open_diff')!
  assert.equal(openDiffLink.payload.planId, planId)
  assert.equal((openDiffLink.payload.targets as unknown[]).length, 2)
})

test('plan export rejects symlinks at .superagent, .superagent/plans, and <slug>.md while allowing symlinked projectRoot', async () => {
  const baseTmp = mkdtempSync(join(tmpdir(), 'sa-plan-export-symlink-'))
  const outsideDir = join(baseTmp, 'outside')
  mkdirSync(outsideDir)

  // Project 1: .superagent/plans is a symlink pointing outside projectRoot
  const projPlansLink = join(baseTmp, 'proj-plans-link')
  mkdirSync(join(projPlansLink, '.superagent'), { recursive: true })
  symlinkSync(outsideDir, join(projPlansLink, '.superagent', 'plans'))

  // Project 2: .superagent itself is a symlink pointing outside projectRoot
  const projRootLink = join(baseTmp, 'proj-superagent-link')
  mkdirSync(projRootLink)
  symlinkSync(outsideDir, join(projRootLink, '.superagent'))

  // Project 3: .superagent/plans/<slug>.md is a symlink pointing outside projectRoot
  const projFileLink = join(baseTmp, 'proj-file-link')
  mkdirSync(join(projFileLink, '.superagent', 'plans'), { recursive: true })
  const outsideExisting = join(outsideDir, 'existing-target.md')
  writeFileSync(outsideExisting, 'ORIGINAL_OUTSIDE_CONTENT', 'utf8')
  symlinkSync(outsideExisting, join(projFileLink, '.superagent', 'plans', 'file-link-existing.md'))
  symlinkSync(
    join(outsideDir, 'dangling-target.md'),
    join(projFileLink, '.superagent', 'plans', 'file-link-dangling.md'),
  )

  // Project 4: projectRoot itself is reached through a symlink (e.g. /var -> /private/var)
  const realProjDir = join(baseTmp, 'real-proj')
  mkdirSync(realProjDir)
  const symlinkedProjRoot = join(baseTmp, 'symlinked-proj-root')
  symlinkSync(realProjDir, symlinkedProjRoot)

  const dbPath = tempDbPath()
  let t = 5_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({ agent, workRoot: join(baseTmp, 'work') })
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    projects: [
      { name: 'demo', kind: 'local', path: projPlansLink },
      { name: 'demo-root-link', kind: 'local', path: projRootLink },
      { name: 'demo-file-link', kind: 'local', path: projFileLink },
      { name: 'demo-symlinked-root', kind: 'local', path: symlinkedProjRoot },
    ],
    sources: [],
    mainSession: new ScriptedMainSession(),
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const aliceToken = hub.users.add('alice', { admin: false })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. Symlinked .superagent/plans -> outsideDir (matches local PoC)
    const created1 = await api('plans/create', aliceToken, {
      title: 'Canary Export Plan',
      slug: 'canary-plan',
      project: 'demo',
      bodyMarkdown: '# Canary\n\nCANARY_PLAN_EXPORT_MARKER',
      syncToProjectFile: false,
    })
    assert.equal(created1.status, 200)
    const exp1 = await api('plans/export', aliceToken, {
      planId: created1.data.plan.id,
      writeToProject: true,
    })
    assert.ok(exp1.status === 400 || exp1.status === 403, `expected 400 or 403, got ${exp1.status}`)
    assert.equal(existsSync(join(outsideDir, 'canary-plan.md')), false)

    // Auto-sync via createPlan and updatePlan must not crash or write outside projectRoot
    const syncedCreate = await api('plans/create', aliceToken, {
      title: 'Canary Synced Plan',
      slug: 'canary-synced',
      project: 'demo',
      bodyMarkdown: '# Synced Canary\n\nCANARY_SYNC_MARKER',
      syncToProjectFile: true,
    })
    assert.equal(syncedCreate.status, 200)
    assert.equal(existsSync(join(outsideDir, 'canary-synced.md')), false)
    const syncedUpdate = await api('plans/update', aliceToken, {
      planId: syncedCreate.data.plan.id,
      bodyMarkdown: '# Synced Canary v2\n\nCANARY_SYNC_MARKER_V2',
    })
    assert.equal(syncedUpdate.status, 200)
    assert.equal(existsSync(join(outsideDir, 'canary-synced.md')), false)

    // 2. Symlinked .superagent -> outsideDir
    const created2 = await api('plans/create', aliceToken, {
      title: 'Root Link Plan',
      slug: 'root-link-plan',
      project: 'demo-root-link',
      bodyMarkdown: '# Root Link',
      syncToProjectFile: false,
    })
    assert.equal(created2.status, 200)
    const exp2 = await api('plans/export', aliceToken, {
      planId: created2.data.plan.id,
      writeToProject: true,
    })
    assert.ok(exp2.status === 400 || exp2.status === 403, `expected 400 or 403, got ${exp2.status}`)
    assert.equal(existsSync(join(outsideDir, 'plans')), false)
    assert.equal(existsSync(join(outsideDir, 'plans', 'root-link-plan.md')), false)

    // 3a. Symlinked <slug>.md -> existing outside file
    const created3a = await api('plans/create', aliceToken, {
      title: 'File Link Existing',
      slug: 'file-link-existing',
      project: 'demo-file-link',
      bodyMarkdown: '# Should Not Overwrite',
      syncToProjectFile: false,
    })
    assert.equal(created3a.status, 200)
    const exp3a = await api('plans/export', aliceToken, {
      planId: created3a.data.plan.id,
      writeToProject: true,
    })
    assert.ok(
      exp3a.status === 400 || exp3a.status === 403,
      `expected 400 or 403, got ${exp3a.status}`,
    )
    assert.equal(readFileSync(outsideExisting, 'utf8'), 'ORIGINAL_OUTSIDE_CONTENT')

    // 3b. Symlinked <slug>.md -> dangling outside file
    const created3b = await api('plans/create', aliceToken, {
      title: 'File Link Dangling',
      slug: 'file-link-dangling',
      project: 'demo-file-link',
      bodyMarkdown: '# Should Not Create Outside',
      syncToProjectFile: false,
    })
    assert.equal(created3b.status, 200)
    const exp3b = await api('plans/export', aliceToken, {
      planId: created3b.data.plan.id,
      writeToProject: true,
    })
    assert.ok(
      exp3b.status === 400 || exp3b.status === 403,
      `expected 400 or 403, got ${exp3b.status}`,
    )
    assert.equal(existsSync(join(outsideDir, 'dangling-target.md')), false)

    // 4. Symlinked projectRoot with real .superagent/plans succeeds cleanly
    const created4 = await api('plans/create', aliceToken, {
      title: 'Symlinked Project Root Plan',
      slug: 'symlinked-root-ok',
      project: 'demo-symlinked-root',
      bodyMarkdown: '# Normal Export Under Symlinked Root',
      syncToProjectFile: false,
    })
    assert.equal(created4.status, 200)
    const exp4 = await api('plans/export', aliceToken, {
      planId: created4.data.plan.id,
      writeToProject: true,
    })
    assert.equal(exp4.status, 200)
    const expectedCanonicalDest = join(
      realpathSync(realProjDir),
      '.superagent',
      'plans',
      'symlinked-root-ok.md',
    )
    assert.equal(exp4.data.export.writtenPath, expectedCanonicalDest)
    assert.equal(existsSync(expectedCanonicalDest), true)
    assert.match(readFileSync(expectedCanonicalDest, 'utf8'), /Normal Export Under Symlinked Root/)
  } finally {
    srv.close()
    await hub.close()
    rmSync(baseTmp, { recursive: true, force: true })
  }
})
