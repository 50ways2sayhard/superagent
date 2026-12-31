// Lifecycle Hooks tests: hooks.yaml load/save/validation, 3-tier resolution & partial updates,
// project rename cascade, acceptPlan/cancelPlan enqueue & approval gates, real ShellHookRunner
// (SA_HOOK_CONTEXT_FILE, external targets, secret env stripping, failure notice, log read guard,
// retry, timeout process-group kill, per-cwd serialization), PlanSession tools, and Client HTTP API / RBAC.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdirSync, readFileSync, symlinkSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { join } from 'node:path'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ShellHookRunner } from '../../src/adapters/hooks/runner.ts'
import { loadHooksFile, saveHooksFile, validateHooks } from '../../src/config/hooks.ts'
import {
  enqueuePlanHooksInTx,
  normalizeHookCwd,
  resolveEffectivePlanHooks,
} from '../../src/hub/services/hooks.ts'
import { planEngine } from '../../src/hub/orchestration/plans/plan-sessions.ts'
import { openStore, tx } from '../../src/hub/store/db.ts'
import { getPlanDetail, PLAN_STATUS_CODE } from '../../src/hub/orchestration/plans/plans.ts'
import { EFFECT_PRIORITY, insertEffect } from '../../src/hub/repos/effects.ts'
import {
  getHookRunById,
  getHookRunCwdById,
  insertHookRun,
  listHookRuns,
  stripHookRunRecord,
  upsertPlanHook,
  upsertPlanTarget,
} from '../../src/hub/repos/hooks.ts'
import { setState } from '../../src/hub/repos/kv.ts'
import {
  bindPlanStepTicket,
  getPlanById,
  getPlanStepByKey,
  insertPlan,
  replacePlanStepsAndDeps,
  updatePlanStatus,
} from '../../src/hub/repos/plans.ts'
import {
  insertTicket,
  listPlanTickets,
  listPlanTicketsForPlans,
  markTicketArchived,
  markTicketEnded,
  updateTicketPhase,
} from '../../src/hub/repos/tickets.ts'
import { readConversationPage, planConversationScope } from '../../src/hub/store/conversation.ts'
import type { HookConfig, HookContextPayload, HookRunnerPort } from '../../src/protocol/hooks.ts'
import type { ProjectConfig, RoleConfig } from '../../src/config/defaults.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import { AcceptAllMainSession, defaultClientSources, ScriptedAgent } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const PROJECTS: ProjectConfig[] = [
  {
    id: 'prj_orchestrator',
    name: 'driver',
    kind: 'local',
    path: '/tmp/placeholder-driver',
  },
  {
    id: 'prj_other',
    name: 'other',
    kind: 'local',
    path: '/tmp/placeholder-other',
  },
]

const ROLES: RoleConfig[] = [
  {
    id: 'role_coder',
    name: 'coder',
    prompt: 'Write code cleanly.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-4-6' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
]

function makeHub(opts: {
  dir?: string
  projects?: ProjectConfig[]
  hooks?: HookConfig[]
  onHooksChanged?: (hooks: HookConfig[]) => void
  hookRunner?: HookRunnerPort
  clientSources?: ReturnType<typeof defaultClientSources>
  now?: () => number
}) {
  const dir = opts.dir ?? tempDir('hooks-hub-')
  const projDir = join(dir, 'driver')
  const otherDir = join(dir, 'other')
  mkdirSync(projDir, { recursive: true })
  mkdirSync(otherDir, { recursive: true })
  const projects = opts.projects ?? [
    { id: 'prj_orchestrator', name: 'driver', kind: 'local', path: projDir },
    { id: 'prj_other', name: 'other', kind: 'local', path: otherDir },
  ]
  const dbPath = join(dir, 'hub.db')
  const hookRunner = opts.hookRunner ?? new ShellHookRunner({ hooksDir: join(dir, '.hooks') })
  const hub = openHub({
    ...(opts.clientSources ? { clientSources: opts.clientSources } : {}),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({
      agent: new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }]),
      workRoot: join(dir, 'work'),
      profiles: [
        {
          id: 'w-coder',
          agent: 'claude_code',
          provider: { name: 'anthropic', kind: 'approved_saas' },
          satisfies: ['coder.high'],
          capabilities: ['tools:write'],
        },
      ],
    }),
    roles: ROLES,
    projects,
    hooks: opts.hooks ?? [],
    onHooksChanged: opts.onHooksChanged,
    hookRunner,
    now: opts.now ?? (() => 1_700_000_000_000),
  })
  return { hub, dir, projDir, otherDir, projects, hookRunner, dbPath }
}

async function startApi(hub: ReturnType<typeof openHub>) {
  const handlers = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => handlers.clientApi(req, res))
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
  return { api, close: () => new Promise<void>((r) => srv.close(() => r())) }
}

function movePlanToPendingAcceptance(dbPath: string, planId: number) {
  const rawDb = openStore(dbPath)
  try {
    tx(rawDb, () => {
      updatePlanStatus(rawDb, planId, PLAN_STATUS_CODE.pending_acceptance, 1_700_000_000_100)
    })
  } finally {
    rawDb.close()
  }
}

async function waitForRuns(
  hub: ReturnType<typeof openHub>,
  predicate: (runs: ReturnType<typeof hub.listHookRuns>) => boolean,
  timeoutMs = 5_000,
) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    await hub.drain()
    const runs = hub.listHookRuns({ limit: 50 })
    if (predicate(runs)) return runs
    await new Promise((r) => setTimeout(r, 25))
  }
  return hub.listHookRuns({ limit: 50 })
}

test('hooks.yaml load/save round-trips and validates constraints strictly', () => {
  const dir = tempDir('hooks-cfg-')
  const file = join(dir, 'nested/hooks.yaml')
  const sample: HookConfig[] = [
    {
      id: 'global-note',
      name: '全局记录',
      enabled: true,
      scope: 'global',
      on: ['plan.completed'],
      priority: 10,
      action: { type: 'command', command: 'echo global', cwd: 'hub_dir', timeoutMs: 5_000 },
      visibility: 'silent',
      vars: { env: 'prod' },
    },
    {
      id: 'driver-clean',
      name: '清理驱动目录',
      enabled: true,
      scope: 'project',
      project: 'driver',
      on: ['plan.completed', 'plan.cancelled'],
      priority: 50,
      action: { type: 'command', command: './cleanup.sh', cwd: 'project', timeoutMs: 30_000 },
      visibility: 'summary',
    },
  ]
  const validated = validateHooks(sample, PROJECTS)
  assert.equal(validated[1].projectId, 'prj_orchestrator')
  saveHooksFile(file, validated)

  const reloaded = loadHooksFile(file, PROJECTS)
  assert.equal(reloaded.migrated, false)
  assert.deepEqual(reloaded.hooks, validated)

  // Accepts camelCase fields directly in YAML.
  const camelFile = join(dir, 'camel.yaml')
  writeFileSync(
    camelFile,
    [
      'version: 1',
      'hooks:',
      '  - id: camel-hook',
      '    name: Camel',
      '    scope: project',
      '    projectId: prj_orchestrator',
      '    on: [plan.completed]',
      '    action:',
      '      command: echo ok',
      '      timeoutMs: 2500',
    ].join('\n'),
  )
  assert.equal(loadHooksFile(camelFile, PROJECTS).hooks[0].action.timeoutMs, 2500)

  // Rejects invalid configs.
  assert.throws(() => validateHooks([{ ...sample[0], id: 'bad id!' }]), /must match/)
  assert.throws(
    () => validateHooks([{ ...sample[0], action: { type: 'command', command: '   ' } }]),
    /non-empty string/,
  )
  assert.throws(
    () => validateHooks([{ ...sample[0], on: ['invalid.event' as any] }]),
    /invalid event/,
  )
  assert.throws(
    () =>
      validateHooks([
        { ...sample[0], action: { type: 'command', command: 'echo x', timeoutMs: 500 } },
      ]),
    /timeout_ms/,
  )
  assert.throws(() => validateHooks([sample[0], { ...sample[0] }]), /duplicate hook id/)
  assert.throws(
    () => validateHooks([{ ...sample[1], project: undefined, projectId: undefined }]),
    /requires projectId or project/,
  )
  assert.throws(
    () => validateHooks([{ ...sample[1], project: 'nope', projectId: undefined }], PROJECTS),
    /unknown project/,
  )
})

test('3-tier resolution, partial savePlanHook update, and project rename propagation', async (t) => {
  let savedHooks: HookConfig[] = []
  const { hub, dbPath } = makeHub({
    hooks: [
      {
        id: 'h-global',
        name: 'Global Hook',
        enabled: true,
        scope: 'global',
        on: ['plan.completed'],
        priority: 20,
        action: { type: 'command', command: 'echo g', cwd: 'hub_dir', timeoutMs: 5_000 },
        visibility: 'summary',
        vars: { a: '1', b: 'global' },
      },
      {
        id: 'h-proj',
        name: 'Project Hook',
        enabled: true,
        scope: 'project',
        projectId: 'prj_orchestrator',
        project: 'driver',
        on: ['plan.completed'],
        priority: 10,
        action: { type: 'command', command: 'echo p', cwd: 'project', timeoutMs: 5_000 },
        visibility: 'summary',
        vars: { b: 'project' },
      },
      {
        id: 'h-other',
        name: 'Other Project Hook',
        enabled: true,
        scope: 'project',
        projectId: 'prj_other',
        project: 'other',
        on: ['plan.completed'],
        priority: 5,
        action: { type: 'command', command: 'echo o', cwd: 'project', timeoutMs: 5_000 },
        visibility: 'summary',
      },
    ],
    onHooksChanged: (next) => {
      savedHooks = next
    },
  })
  t.after(() => hub.close())

  const created = hub.createPlan({
    title: 'Three Tier Plan',
    project: 'driver',
    initiator: 'alice',
    status: 'pending_review',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id

  // Override project hook command + vars, disable global hook, add custom hook.
  const ov1 = hub.savePlanHook(
    planId,
    { id: 'h-global', kind: 'override', baseHookId: 'h-global', enabled: false },
    { login: 'alice', admin: true },
  )
  assert.equal(ov1.ok, true)
  const ov2 = hub.savePlanHook(
    planId,
    {
      id: 'h-proj',
      kind: 'override',
      baseHookId: 'h-proj',
      command: 'echo p-override',
      vars: { b: 'override' },
    },
    { login: 'alice', admin: true },
  )
  assert.equal(ov2.ok, true)
  const cust = hub.savePlanHook(
    planId,
    {
      id: 'h-custom',
      kind: 'custom',
      name: 'Custom Clean',
      command: 'echo custom',
      priority: 15,
      cwd: 'hub_dir',
      on: ['plan.completed'],
    },
    { login: 'alice', admin: true },
  )
  assert.equal(cust.ok, true)

  // Partial update toggling enabled on custom hook preserves command, name, cwd, and on.
  const toggledOff = hub.savePlanHook(
    planId,
    { id: 'h-custom', kind: 'custom', enabled: false },
    { login: 'alice', admin: true },
  )
  assert.equal(toggledOff.ok, true)
  if (!toggledOff.ok) return
  assert.equal(toggledOff.entry.command, 'echo custom')
  assert.equal(toggledOff.entry.name, 'Custom Clean')
  assert.equal(toggledOff.entry.cwd, 'hub_dir')
  assert.deepEqual(toggledOff.entry.on, ['plan.completed'])
  assert.equal(toggledOff.entry.enabled, false)

  // Plan-level vars override hook vars.
  hub.setPlanHookVars(
    planId,
    { b: 'plan-var', c: 'extra' },
    { by: { login: 'alice', admin: true } },
  )

  const db = openStore(dbPath)
  try {
    const detail = hub.getPlan(planId)!
    assert.deepEqual(
      detail.hooks!.map((h) => h.id),
      ['h-proj', 'h-custom', 'h-global'],
    )
    const projHook = detail.hooks!.find((h) => h.id === 'h-proj')!
    assert.equal(projHook.overridden, true)
    assert.equal(projHook.command, 'echo p-override')
    assert.deepEqual(projHook.vars, { b: 'plan-var', c: 'extra' })
    assert.equal(detail.hooks!.find((h) => h.id === 'h-global')!.enabled, false)
    assert.equal(
      detail.hooks!.some((h) => h.id === 'h-other'),
      false,
    )
    // Direct resolver sanity check.
    const direct = resolveEffectivePlanHooks(
      db,
      hub.listHooks(),
      [{ id: 'prj_orchestrator', name: 'driver', kind: 'local', path: '/tmp' }],
      { id: planId, projectId: 'prj_orchestrator', projectName: 'driver' },
    )
    assert.equal(direct.length, 3)
  } finally {
    db.close()
  }

  // Renaming a project updates bound project hook metadata and invokes onHooksChanged.
  hub.setProjects(
    'alice',
    [
      { id: 'prj_orchestrator', name: 'driver-v2', kind: 'local', path: '/tmp/driver-v2' },
      { id: 'prj_other', name: 'other', kind: 'local', path: '/tmp/other' },
    ],
    { renamed: { from: 'driver', to: 'driver-v2' } },
  )
  const renamedHook = savedHooks.find((h) => h.id === 'h-proj')
  assert.equal(renamedHook?.project, 'driver-v2')
  assert.equal(renamedHook?.projectId, 'prj_orchestrator')
})

test('ShellHookRunner executes cleanup on external target, strips secrets, logs failures, retries, kills timeouts, and serializes per cwd', async (t) => {
  const dir = tempDir('hooks-exec-')
  const externalTarget = tempDir('hooks-ext-target-')
  const tempFile = join(externalTarget, 'stale.tmp')
  const capturedCtxPath = join(dir, 'captured-ctx.json')
  const capturedEnvPath = join(dir, 'captured-env.txt')
  const flagFile = join(dir, 'allow-retry')
  const orderLog = join(dir, 'order.log')
  writeFileSync(tempFile, 'junk')

  const prevApiKey = process.env.ANTHROPIC_API_KEY
  const prevSaAdmin = process.env.SA_ADMIN
  process.env.ANTHROPIC_API_KEY = 'sk-secret-must-not-leak'
  process.env.SA_ADMIN = 'secret-admin'
  t.after(() => {
    if (prevApiKey === undefined) delete process.env.ANTHROPIC_API_KEY
    else process.env.ANTHROPIC_API_KEY = prevApiKey
    if (prevSaAdmin === undefined) delete process.env.SA_ADMIN
    else process.env.SA_ADMIN = prevSaAdmin
  })

  const cleanupScript = join(dir, 'clean.mjs')
  writeFileSync(
    cleanupScript,
    [
      "import { readFileSync, writeFileSync, unlinkSync, existsSync } from 'node:fs'",
      `const ctx = JSON.parse(readFileSync(process.env.SA_HOOK_CONTEXT_FILE, 'utf8'))`,
      `writeFileSync(${JSON.stringify(capturedCtxPath)}, JSON.stringify(ctx, null, 2))`,
      `writeFileSync(${JSON.stringify(capturedEnvPath)}, JSON.stringify({ key: process.env.ANTHROPIC_API_KEY ?? '', admin: process.env.SA_ADMIN ?? '', customVar: process.env.SA_VAR_MODE ?? '', hookId: process.env.SA_HOOK_ID, event: process.env.SA_HOOK_EVENT, slug: process.env.SA_PLAN_SLUG }))`,
      'for (const tgt of ctx.targets) {',
      "  const f = tgt.path + '/stale.tmp'",
      '  if (existsSync(f)) unlinkSync(f)',
      '}',
      "console.log('cleaned external targets')",
    ].join('\n'),
  )

  const flakyScript = join(dir, 'flaky.sh')
  writeFileSync(
    flakyScript,
    `#!/bin/sh\nif [ ! -f "${flagFile}" ]; then echo "missing flag" >&2; exit 3; fi\necho "retry ok"\n`,
    { mode: 0o755 },
  )

  const hooks: HookConfig[] = [
    {
      id: 'ext-clean',
      name: '清理外部目标工作区',
      enabled: true,
      scope: 'project',
      projectId: 'prj_orchestrator',
      project: 'driver',
      on: ['plan.completed'],
      priority: 10,
      action: {
        type: 'command',
        command: `node "${cleanupScript}"`,
        cwd: 'project',
        timeoutMs: 10_000,
      },
      visibility: 'summary',
      vars: { mode: 'full' },
    },
    {
      id: 'flaky-hook',
      name: '可重试校验',
      enabled: true,
      scope: 'project',
      projectId: 'prj_orchestrator',
      project: 'driver',
      on: ['plan.completed'],
      priority: 20,
      action: { type: 'command', command: flakyScript, cwd: 'project', timeoutMs: 10_000 },
      visibility: 'summary',
    },
    {
      id: 'serial-1',
      name: '串行一',
      enabled: true,
      scope: 'global',
      on: ['plan.cancelled'],
      priority: 10,
      action: {
        type: 'command',
        command: `echo start-1 >> "${orderLog}"; sleep 0.15; echo end-1 >> "${orderLog}"`,
        cwd: 'hub_dir',
        timeoutMs: 5_000,
      },
      visibility: 'silent',
    },
    {
      id: 'serial-2',
      name: '串行二',
      enabled: true,
      scope: 'global',
      on: ['plan.cancelled'],
      priority: 20,
      action: {
        type: 'command',
        command: `echo start-2 >> "${orderLog}"; echo end-2 >> "${orderLog}"`,
        cwd: 'hub_dir',
        timeoutMs: 5_000,
      },
      visibility: 'silent',
    },
    {
      id: 'skip-me',
      name: '将被跳过',
      enabled: true,
      scope: 'project',
      projectId: 'prj_orchestrator',
      project: 'driver',
      on: ['plan.completed'],
      priority: 30,
      action: { type: 'command', command: 'echo should-not-run', cwd: 'project', timeoutMs: 5_000 },
      visibility: 'summary',
    },
    {
      id: 'timeout-hook',
      name: '超时测试',
      enabled: true,
      scope: 'global',
      on: ['plan.completed'],
      priority: 40,
      action: { type: 'command', command: 'sleep 10', cwd: 'hub_dir', timeoutMs: 1_000 },
      visibility: 'summary',
    },
  ]

  const { hub, dbPath, hookRunner } = makeHub({ dir, hooks })
  t.after(() => hub.close())

  const created = hub.createPlan({
    title: 'Multi Workspace Plan',
    slug: 'mw-plan',
    project: 'driver',
    initiator: 'alice',
    status: 'pending_review',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id

  // Register external workspace target via PlanEngine (same path PlanSession tool uses).
  const rawDb = openStore(dbPath)
  try {
    const engine = planEngine({
      db: rawDb,
      now: () => 1_700_000_000_000,
      sources: new Map(),
      executor: {} as any,
      mainSession: new AcceptAllMainSession(),
      allowlist: ['alice'],
      settings: {} as any,
      roles: ROLES,
      projects: [
        { id: 'prj_orchestrator', name: 'driver', kind: 'local', path: join(dir, 'driver') },
      ],
      lifecycleHooks: hooks,
      hubDir: dir,
      timing: {} as any,
      rules: [],
      policyVersion: 'v1',
    })
    const reg = engine.registerPlanTarget!(planId, {
      key: 'ext-repo',
      path: externalTarget,
      kind: 'workspace',
      note: 'Driven external repo',
    })
    assert.equal(reg.ok, true)
    engine.setPlanHookContext!(planId, { vars: { extra: 'yes' } })
    const proposed = engine.proposePlanHook!(planId, {
      id: 'agent-unapproved',
      name: 'Agent Cleanup',
      command: 'echo agent-ran',
    })
    assert.equal(proposed.ok, true)
    if (proposed.ok) assert.equal(proposed.requiresApproval, true)

    const pCtx = engine.planContext(planId)
    assert.equal('error' in pCtx, false)
    if (!('error' in pCtx)) {
      assert.equal(pCtx.targets?.[0]?.key, 'ext-repo')
      assert.equal(pCtx.hookVars?.extra, 'yes')
    }

    // Also add a second target and remove it.
    engine.registerPlanTarget!(planId, { key: 'temp-del', path: '/tmp/del', kind: 'temp' })
    const removed = engine.removePlanTarget!(planId, { key: 'temp-del' })
    assert.equal(removed.ok, true)
    assert.equal(
      getPlanDetail(
        {
          db: rawDb,
          now: () => 1_700_000_000_000,
          projects: [],
          lifecycleHooks: hooks,
          hubDir: dir,
        },
        planId,
      )?.targets?.length,
      1,
    )
  } finally {
    rawDb.close()
  }

  movePlanToPendingAcceptance(dbPath, planId)
  const acc = hub.acceptPlan(planId, {
    by: { login: 'alice', admin: true },
    skipHookIds: ['skip-me'],
    // Do NOT approve 'agent-unapproved' yet.
  })
  assert.equal(acc.ok, true)

  const runs = await waitForRuns(
    hub,
    (list) =>
      list.length >= 5 && list.every((r) => r.status !== 'pending' && r.status !== 'running'),
    10_000,
  )

  const byHook = new Map(runs.map((r) => [r.hookId, r]))
  assert.equal(byHook.get('ext-clean')?.status, 'succeeded')
  assert.equal(byHook.get('skip-me')?.status, 'skipped')
  assert.equal(byHook.get('agent-unapproved')?.status, 'skipped')
  assert.equal(byHook.get('agent-unapproved')?.summary, 'unapproved_agent_hook')
  assert.equal(byHook.get('flaky-hook')?.status, 'failed')
  assert.equal(byHook.get('flaky-hook')?.exitCode, 3)
  assert.equal(byHook.get('timeout-hook')?.status, 'timed_out')

  // External target file was actually cleaned using SA_HOOK_CONTEXT_FILE.
  assert.equal(existsSync(tempFile), false)
  const capturedCtx = JSON.parse(readFileSync(capturedCtxPath, 'utf8')) as HookContextPayload
  assert.equal(capturedCtx.plan.slug, 'mw-plan')
  assert.equal(capturedCtx.project?.name, 'driver')
  assert.equal(capturedCtx.targets.length, 1)
  assert.equal(capturedCtx.targets[0].path, externalTarget)
  assert.equal(capturedCtx.vars.mode, 'full')
  assert.equal(capturedCtx.vars.extra, 'yes')

  // Secrets stripped from env.
  const capturedEnv = JSON.parse(readFileSync(capturedEnvPath, 'utf8')) as Record<string, string>
  assert.equal(capturedEnv.key, '')
  assert.equal(capturedEnv.admin, '')
  assert.equal(capturedEnv.customVar, 'full')
  assert.equal(capturedEnv.hookId, 'ext-clean')
  assert.equal(capturedEnv.event, 'plan.completed')
  assert.equal(capturedEnv.slug, 'mw-plan')

  // Log reading & path traversal guard.
  const flakyRun = byHook.get('flaky-hook')!
  const logRes = await hub.readHookRunLog(flakyRun.id)
  assert.equal(logRes.ok, true)
  if (logRes.ok) assert.match(logRes.content, /missing flag/)
  const traversal = await hookRunner.readLog('/etc/passwd')
  assert.equal(traversal.ok, false)

  // Visible failed notice in plan:<id> conversation.
  const readDb = openStore(dbPath)
  try {
    const conv = readConversationPage(readDb, { to: planConversationScope(planId), limit: 20 })
    assert.equal(
      conv.items.some((i) => i.status === 'failed' && i.text.includes('可重试校验')),
      true,
    )
    assert.equal(
      conv.items.some((i) => i.status === 'ready' && i.text.includes('清理外部目标工作区')),
      true,
    )
  } finally {
    readDb.close()
  }

  // Retry flaky hook after creating flagFile.
  writeFileSync(flagFile, 'ok')
  const retried = hub.retryHookRun(flakyRun.id, { login: 'alice', admin: true })
  assert.equal(retried.ok, true)
  if (!retried.ok) return
  assert.equal(retried.run.retryOfRunId, flakyRun.id)
  const afterRetry = await waitForRuns(hub, (list) =>
    list.some((r) => r.id === retried.run.id && r.status === 'succeeded'),
  )
  assert.equal(afterRetry.find((r) => r.id === retried.run.id)?.status, 'succeeded')

  // cancelPlan triggers plan.cancelled hooks serialized per cwd.
  const plan2 = hub.createPlan({
    title: 'Cancel Serial Plan',
    project: 'driver',
    initiator: 'alice',
    status: 'pending_review',
  })
  assert.equal(plan2.ok, true)
  if (!plan2.ok) return
  const cancelled = hub.cancelPlan(plan2.plan.id, {
    by: { login: 'alice', admin: true },
    reason: 'test',
  })
  assert.equal(cancelled.ok, true)
  await waitForRuns(
    hub,
    (list) =>
      list.filter((r) => r.planId === plan2.plan.id && r.status === 'succeeded').length >= 2,
  )
  const lines = readFileSync(orderLog, 'utf8').trim().split('\n')
  assert.deepEqual(lines, ['start-1', 'end-1', 'start-2', 'end-2'])
})

test('HTTP API routes enforce RBAC (readonly_debug) and explicit agent hook approval on accept', async (t) => {
  const { hub, dbPath } = makeHub({})
  const srv = await startApi(hub)
  t.after(async () => {
    await srv.close()
    await hub.close()
  })

  const adminToken = hub.users.add('alice', { admin: true })
  const readonlyToken = hub.users.add('observer', { admin: false, scope: 'readonly_debug' })

  // Save a project hook via HTTP API.
  const saved = await srv.api('hooks/save', adminToken, {
    hook: {
      id: 'api-hook',
      name: 'API Hook',
      enabled: true,
      scope: 'project',
      projectId: 'prj_orchestrator',
      on: ['plan.completed'],
      priority: 100,
      action: { type: 'command', command: 'echo api-ok', cwd: 'project', timeoutMs: 5_000 },
      visibility: 'summary',
    },
  })
  assert.equal(saved.status, 200)
  assert.equal(saved.data.hooks.length, 1)

  // readonly_debug can read hooks/runs, cannot mutate hooks or retry.
  assert.equal((await srv.api('hooks', readonlyToken, undefined, 'GET')).status, 200)
  assert.equal((await srv.api('hooks/runs', readonlyToken, undefined, 'GET')).status, 200)
  assert.equal((await srv.api('hooks/save', readonlyToken, { hook: { id: 'x' } })).status, 403)
  assert.equal((await srv.api('hooks/delete', readonlyToken, { id: 'api-hook' })).status, 403)
  assert.equal((await srv.api('hooks/retry', readonlyToken, { runId: 'hr_none' })).status, 403)

  // Create plan, add target, save plan hook, delete plan hook.
  const planRes = await srv.api('plans/create', adminToken, {
    title: 'API Plan',
    project: 'driver',
  })
  assert.equal(planRes.status, 200)
  const planId = planRes.data.plan.id as number

  const tgtRes = await srv.api('plans/targets/save', adminToken, {
    planId,
    key: 'ws1',
    path: '/tmp/ws1',
    kind: 'workspace',
  })
  assert.equal(tgtRes.status, 200)
  assert.equal(tgtRes.data.targets.length, 1)

  const customRes = await srv.api('plans/hooks/save', adminToken, {
    planId,
    hookId: 'plan-custom',
    kind: 'custom',
    name: 'Plan Custom',
    command: 'echo plan-custom',
    on: ['plan.completed'],
  })
  assert.equal(customRes.status, 200)

  // Inject an unapproved agent-proposed hook directly and explicitly approve it during plans/accept.
  const rawDb = openStore(dbPath)
  try {
    const engine = planEngine({
      db: rawDb,
      now: () => 1_700_000_000_000,
      sources: new Map(),
      executor: {} as any,
      mainSession: new AcceptAllMainSession(),
      allowlist: ['alice'],
      settings: {} as any,
      roles: ROLES,
      projects: [{ id: 'prj_orchestrator', name: 'driver', kind: 'local', path: '/tmp' }],
      lifecycleHooks: hub.listHooks(),
      timing: {} as any,
      rules: [],
      policyVersion: 'v1',
    })
    engine.proposePlanHook!(planId, {
      id: 'agent-approved',
      name: 'Agent Approved',
      command: 'echo agent-approved',
    })
  } finally {
    rawDb.close()
  }

  movePlanToPendingAcceptance(dbPath, planId)
  const accRes = await srv.api('plans/accept', adminToken, {
    planId,
    skipHookIds: ['api-hook'],
    approvedPlanHookIds: ['agent-approved'],
  })
  assert.equal(accRes.status, 200)

  const runs = await waitForRuns(
    hub,
    (list) =>
      list.filter((r) => r.planId === planId && r.status !== 'pending' && r.status !== 'running')
        .length === 3,
  )
  const byId = new Map(runs.filter((r) => r.planId === planId).map((r) => [r.hookId, r]))
  assert.equal(byId.get('api-hook')?.status, 'skipped')
  assert.equal(byId.get('plan-custom')?.status, 'succeeded')
  assert.equal(byId.get('agent-approved')?.status, 'succeeded')

  const logRes = await srv.api(
    'hooks/run-log',
    readonlyToken,
    { runId: byId.get('agent-approved')!.id },
    'GET',
  )
  assert.equal(logRes.status, 200)
  assert.match(logRes.data.content, /agent-approved/)

  // Clean up target, plan hook, and global/project hook.
  assert.equal(
    (await srv.api('plans/targets/delete', adminToken, { planId, key: 'ws1' })).status,
    200,
  )
  assert.equal(
    (await srv.api('plans/hooks/delete', adminToken, { planId, hookId: 'plan-custom' })).status,
    200,
  )
  assert.equal((await srv.api('hooks/delete', adminToken, { id: 'api-hook' })).status, 200)
  assert.equal((await srv.api('hooks', adminToken, undefined, 'GET')).data.hooks.length, 0)
})

test('ShellHookRunner ring buffer captures head/tail across thresholds, handles >64 KiB chunks, flushes logs before resolve, and guards readLog', async () => {
  const dir = tempDir('sa-hook-ring-')
  const hooksDir = join(dir, '.hooks')
  const workDir = join(dir, 'work')
  mkdirSync(workDir, { recursive: true })
  const runner = new ShellHookRunner({ hooksDir })

  const makeReq = (runId: string, command: string) => ({
    runId,
    hookId: 'ring-test',
    event: 'plan.completed' as const,
    command,
    cwd: workDir,
    timeoutMs: 10_000,
    context: {
      event: 'plan.completed' as const,
      hookId: 'ring-test',
      hookName: 'Ring Test',
      runId,
      triggeredAt: 1_700_000_000_000,
      triggeredBy: 'alice',
      plan: {
        id: 1,
        slug: 'ring-plan',
        title: 'Ring Plan',
        status: 'completed',
        initiator: 'alice',
      },
      project: null,
      tickets: [],
      targets: [],
      vars: {},
    },
  })

  // 1. Below MAX_CAPTURE_BYTES (between 64 KiB and 128 KiB, exercising ring wrap without truncation).
  const midRes = await runner.run(
    makeReq(
      'run_mid',
      `node -e "process.stdout.write('HEAD_MID_MARKER\\n'); for (let i = 0; i < 90; i++) process.stdout.write('m'.repeat(1024)); process.stdout.write('\\nTAIL_MID_MARKER\\n')"`,
    ),
  )
  assert.equal(midRes.status, 'succeeded')
  assert.ok(midRes.summary?.includes('HEAD_MID_MARKER'))
  assert.ok(midRes.summary?.includes('TAIL_MID_MARKER'))
  const midLog = await runner.readLog(midRes.logPath, { tailBytes: 128 * 1024 })
  assert.equal(midLog.ok, true)
  if (midLog.ok) {
    assert.equal(midLog.truncated, false)
    assert.ok(midLog.content.startsWith('HEAD_MID_MARKER\n'))
    assert.ok(midLog.content.endsWith('\nTAIL_MID_MARKER\n'))
  }

  // 2. Above MAX_CAPTURE_BYTES (> 128 KiB): head and tail both captured accurately across ring wrap.
  const overRes = await runner.run(
    makeReq(
      'run_over',
      `node -e "process.stdout.write('HEAD_OVER_MARKER\\n'); for (let i = 0; i < 200; i++) process.stdout.write(String(i % 10).repeat(1024)); process.stdout.write('\\nTAIL_OVER_MARKER\\n')"`,
    ),
  )
  assert.equal(overRes.status, 'succeeded')
  assert.ok(overRes.summary?.includes('HEAD_OVER_MARKER'))
  assert.ok(overRes.summary?.includes('TAIL_OVER_MARKER'))

  // 3. Single chunk larger than 64 KiB followed by a small chunk.
  const bigChunkRes = await runner.run(
    makeReq(
      'run_big_chunk',
      `node -e "const b = Buffer.alloc(100 * 1024, 'x'); b.write('BIG_HEAD_START', 0); b.write('BIG_CHUNK_TAIL', b.length - 14); process.stdout.write(b); process.stdout.write('\\nAFTER_BIG_CHUNK\\n')"`,
    ),
  )
  assert.equal(bigChunkRes.status, 'succeeded')
  assert.ok(bigChunkRes.summary?.includes('BIG_HEAD_START'))
  assert.ok(bigChunkRes.summary?.includes('BIG_CHUNK_TAIL\nAFTER_BIG_CHUNK'))

  // 4. Multi-MiB output: log stream must finish flushing before run() resolves.
  const flushRes = await runner.run(
    makeReq(
      'run_flush',
      `node -e "const chunk = 'z'.repeat(32 * 1024); for (let i = 0; i < 64; i++) process.stdout.write(chunk); process.stdout.write('\\nFLUSH_SENTINEL_END\\n')"`,
    ),
  )
  assert.equal(flushRes.status, 'succeeded')
  const flushedLog = await runner.readLog(flushRes.logPath, { tailBytes: 4096 })
  assert.equal(flushedLog.ok, true)
  if (flushedLog.ok) {
    assert.equal(flushedLog.truncated, true)
    assert.ok(flushedLog.content.endsWith('\nFLUSH_SENTINEL_END\n'))
  }

  // 5. readLog path traversal (direct & symlink), missing file (ENOENT), and directory rejection.
  const directTraversal = await runner.readLog('/etc/passwd')
  assert.equal(directTraversal.ok, false)
  if (!directTraversal.ok) assert.match(directTraversal.error, /escapes hooks directory/)

  const outsideFile = join(dir, 'secret.txt')
  writeFileSync(outsideFile, 'top-secret')
  const escapeLink = join(hooksDir, 'escape.log')
  symlinkSync(outsideFile, escapeLink)
  const symlinkTraversal = await runner.readLog(escapeLink)
  assert.equal(symlinkTraversal.ok, false)
  if (!symlinkTraversal.ok) assert.match(symlinkTraversal.error, /escapes hooks directory/)

  const missing = await runner.readLog(join(hooksDir, 'does-not-exist.log'))
  assert.equal(missing.ok, false)
  if (!missing.ok) assert.equal(missing.error, 'hook log not found')

  const notAFile = await runner.readLog(hooksDir)
  assert.equal(notAFile.ok, false)
  if (!notAFile.ok) assert.equal(notAFile.error, 'hook log path is not a file')

  // 6. UTF-8 multi-byte boundary alignment across >128 KiB summary truncation and truncated readLog.
  const utf8Res = await runner.run(
    makeReq('run_utf8', `node -e "process.stdout.write('中'.repeat(50000))"`),
  )
  assert.equal(utf8Res.status, 'succeeded')
  assert.ok(utf8Res.summary && !utf8Res.summary.includes('\uFFFD'))
  const utf8Log = await runner.readLog(utf8Res.logPath, { tailBytes: 1024 })
  assert.equal(utf8Log.ok, true)
  if (utf8Log.ok) {
    assert.equal(utf8Log.truncated, true)
    assert.equal(utf8Log.content.includes('\uFFFD'), false)
    assert.ok(utf8Log.content.startsWith('中'))
  }
})

test('ShellHookRunner.close() racing with async run() setup aborts without spawning orphan child processes', async () => {
  const dir = tempDir('sa-hook-close-race-')
  const hooksDir = join(dir, '.hooks')
  const workDir = join(dir, 'work')
  mkdirSync(workDir, { recursive: true })
  const runner = new ShellHookRunner({ hooksDir })
  const sentinelPath = join(dir, 'orphan-spawned.txt')

  const makeReq = (runId: string) => ({
    runId,
    hookId: 'close-race',
    event: 'plan.completed' as const,
    command: `touch "${sentinelPath}" && sleep 30`,
    cwd: workDir,
    timeoutMs: 10_000,
    context: {
      event: 'plan.completed' as const,
      hookId: 'close-race',
      hookName: 'Close Race',
      runId,
      triggeredAt: 1_700_000_000_000,
      triggeredBy: 'alice',
      plan: {
        id: 1,
        slug: 'close-race-plan',
        title: 'Close Race Plan',
        status: 'completed',
        initiator: 'alice',
      },
      project: null,
      tickets: [],
      targets: [],
      vars: {},
    },
  })

  // Start run() and immediately invoke close() while run() is suspended on async fs setup.
  const runPromise = runner.run(makeReq('run_race_1'))
  const closePromise = runner.close()
  const [raceRes] = await Promise.all([runPromise, closePromise])
  assert.equal(raceRes.status, 'failed')
  assert.equal(raceRes.error, 'aborted during hub shutdown')

  // Subsequent run() after close() also aborts immediately without spawning.
  const afterCloseRes = await runner.run(makeReq('run_race_2'))
  assert.equal(afterCloseRes.status, 'failed')
  assert.equal(afterCloseRes.error, 'aborted during hub shutdown')

  // Give any hypothetical leaked shell time to touch the sentinel file, then verify none ran.
  await new Promise((r) => setTimeout(r, 50))
  assert.equal(existsSync(sentinelPath), false)
})

test('non-admin plan initiator cannot save plan hooks/targets, approve hooks, or retry unapproved agent hooks', async (t) => {
  const { hub, dbPath } = makeHub({})
  const srv = await startApi(hub)
  t.after(async () => {
    await srv.close()
    await hub.close()
  })

  const adminToken = hub.users.add('alice', { admin: true })
  const userToken = hub.users.add('bob', { admin: false, scope: 'full' })

  // Admin creates a plan so we can also verify cross-user hook deletion is rejected.
  const alicePlanRes = await srv.api('plans/create', adminToken, {
    title: 'Alice Plan',
    project: 'driver',
  })
  assert.equal(alicePlanRes.status, 200)
  const alicePlanId = alicePlanRes.data.plan.id as number

  // Regular non-admin user bob creates their own plan.
  const bobPlanRes = await srv.api('plans/create', userToken, {
    title: 'Bob Plan',
    project: 'driver',
  })
  assert.equal(bobPlanRes.status, 200)
  const bobPlanId = bobPlanRes.data.plan.id as number

  // Non-admin bob cannot save custom or override plan hooks, nor register plan targets.
  assert.equal(
    (
      await srv.api('plans/hooks/save', userToken, {
        planId: bobPlanId,
        hook: {
          id: 'canary-hook',
          kind: 'custom',
          on: ['plan.cancelled'],
          command: 'printf MARKER_NON_ADMIN_HOOK_EXEC',
          cwd: 'hub_dir',
        },
      })
    ).status,
    403,
  )
  assert.equal(
    (
      await srv.api('plans/hooks/save', userToken, {
        planId: bobPlanId,
        hookId: 'base-override',
        kind: 'override',
        baseHookId: 'api-hook',
        command: 'echo override-cmd',
      })
    ).status,
    403,
  )
  assert.equal(
    (
      await srv.api('plans/targets/save', userToken, {
        planId: bobPlanId,
        key: 'ws-bob',
        path: '/tmp/ws-bob',
        kind: 'workspace',
      })
    ).status,
    403,
  )

  // Defense-in-depth: direct hub calls with admin: false are also rejected with 403.
  const directHook = hub.savePlanHook(
    bobPlanId,
    {
      id: 'direct-custom',
      kind: 'custom',
      command: 'echo direct-should-fail',
      on: ['plan.cancelled'],
    },
    { login: 'bob', admin: false },
  )
  assert.equal(directHook.ok, false)
  if (!directHook.ok) assert.equal(directHook.status, 403)

  const directTarget = hub.registerPlanTarget(
    bobPlanId,
    { key: 'direct-tgt', path: '/tmp/direct-tgt', kind: 'workspace' },
    { login: 'bob', admin: false },
  )
  assert.equal(directTarget.ok, false)
  if (!directTarget.ok) assert.equal(directTarget.status, 403)

  // Non-admin bob cannot delete hooks on another user's plan.
  assert.equal(
    (
      await srv.api('plans/hooks/delete', userToken, {
        planId: alicePlanId,
        hookId: 'nonexistent',
      })
    ).status,
    403,
  )

  // Inject an unapproved agent-proposed hook on bob's plan.
  const rawDb = openStore(dbPath)
  try {
    const engine = planEngine({
      db: rawDb,
      now: () => 1_700_000_000_000,
      sources: new Map(),
      executor: {} as any,
      mainSession: new AcceptAllMainSession(),
      allowlist: ['alice', 'bob'],
      settings: {} as any,
      roles: ROLES,
      projects: [{ id: 'prj_orchestrator', name: 'driver', kind: 'local', path: '/tmp' }],
      lifecycleHooks: hub.listHooks(),
      timing: {} as any,
      rules: [],
      policyVersion: 'v1',
    })
    const proposed = engine.proposePlanHook!(bobPlanId, {
      id: 'bob-agent-hook',
      name: 'Bob Agent Hook',
      command: 'echo bob-agent-should-not-run',
      on: ['plan.completed', 'plan.cancelled'],
    })
    assert.equal(proposed.ok, true)
  } finally {
    rawDb.close()
  }

  // Non-admin bob cannot pass approvedPlanHookIds on plans/accept or plans/cancel.
  movePlanToPendingAcceptance(dbPath, bobPlanId)
  assert.equal(
    (
      await srv.api('plans/accept', userToken, {
        planId: bobPlanId,
        approvedPlanHookIds: ['bob-agent-hook'],
      })
    ).status,
    403,
  )
  assert.equal(
    (
      await srv.api('plans/cancel', userToken, {
        planId: bobPlanId,
        approvedPlanHookIds: ['bob-agent-hook'],
      })
    ).status,
    403,
  )

  // Non-admin bob can still cancel their own plan without approvedPlanHookIds (skipHookIds allowed).
  const cancelRes = await srv.api('plans/cancel', userToken, {
    planId: bobPlanId,
    skipHookIds: ['some-hook'],
    reason: 'done testing',
  })
  assert.equal(cancelRes.status, 200)

  const runs = await waitForRuns(
    hub,
    (list) => list.filter((r) => r.planId === bobPlanId).length >= 1,
  )
  const agentRun = runs.find((r) => r.planId === bobPlanId && r.hookId === 'bob-agent-hook')
  assert.ok(agentRun)
  assert.equal(agentRun.status, 'skipped')
  assert.equal(agentRun.summary, 'unapproved_agent_hook')

  // Non-admin bob cannot bypass approval by retrying the skipped unapproved agent hook run.
  assert.equal((await srv.api('hooks/retry', userToken, { runId: agentRun.id })).status, 403)

  // Non-admin bob can still accept a separate own plan without approvedPlanHookIds.
  const bobPlan2Res = await srv.api('plans/create', userToken, {
    title: 'Bob Accept Plan',
    project: 'driver',
  })
  assert.equal(bobPlan2Res.status, 200)
  const bobPlan2Id = bobPlan2Res.data.plan.id as number
  movePlanToPendingAcceptance(dbPath, bobPlan2Id)
  assert.equal(
    (
      await srv.api('plans/accept', userToken, {
        planId: bobPlan2Id,
        skipHookIds: ['some-hook'],
      })
    ).status,
    200,
  )
})

function deferred<T = void>() {
  let resolve!: (value: T | PromiseLike<T>) => void
  let reject!: (reason?: unknown) => void
  const promise = new Promise<T>((res, rej) => {
    resolve = res
    reject = rej
  })
  return { promise, resolve, reject }
}

function waitUntil(cond: () => boolean, timeoutMs = 2_000): Promise<void> {
  if (cond()) return Promise.resolve()
  return new Promise((resolve, reject) => {
    const start = Date.now()
    const iv = setInterval(() => {
      if (cond()) {
        clearInterval(iv)
        resolve()
        return
      }
      if (Date.now() - start >= timeoutMs) {
        clearInterval(iv)
        reject(new Error(`waitUntil timed out after ${timeoutMs}ms`))
      }
    }, 5)
  })
}

test('same-directory hook burst claims at most 1 slot, preserves FIFO order, records normalized cwd on retry, and does not starve other projects or unrelated effects', async (t) => {
  const gates = new Map<string, ReturnType<typeof deferred<void>>>()
  const startedOrder: string[] = []
  let activeInDriver = 0
  let peakInDriver = 0
  let driverDir = ''
  let otherDir = ''

  const fakeRunner: HookRunnerPort = {
    async run(input) {
      startedOrder.push(input.hookId)
      if (input.cwd === driverDir) {
        activeInDriver++
        if (activeInDriver > peakInDriver) peakInDriver = activeInDriver
      }
      try {
        const gate = gates.get(input.hookId)
        if (gate) await gate.promise
        return {
          status: 'succeeded',
          exitCode: 0,
          durationMs: 5,
          summary: `ok:${input.hookId}`,
          logPath: '',
          contextPath: '',
        }
      } finally {
        if (input.cwd === driverDir) activeInDriver--
      }
    },
    readLog: async () => ({ ok: false, error: 'not found' }),
    close: async () => {},
  }

  for (let i = 1; i <= 5; i++) gates.set(`driver-h${i}`, deferred<void>())

  const hooks: HookConfig[] = [
    ...[1, 2, 3, 4, 5].map((i): HookConfig => ({
      id: `driver-h${i}`,
      name: `Driver Hook ${i}`,
      enabled: true,
      scope: 'project',
      projectId: 'prj_orchestrator',
      project: 'driver',
      on: ['plan.completed'],
      priority: i * 10,
      action: { type: 'command', command: `echo driver-${i}`, cwd: 'project', timeoutMs: 5_000 },
      visibility: 'silent',
    })),
    {
      id: 'other-h1',
      name: 'Other Project Hook',
      enabled: true,
      scope: 'project',
      projectId: 'prj_other',
      project: 'other',
      on: ['plan.completed'],
      priority: 10,
      action: { type: 'command', command: 'echo other-1', cwd: 'project', timeoutMs: 5_000 },
      visibility: 'silent',
    },
  ]

  const setup = makeHub({
    hooks,
    hookRunner: fakeRunner,
    clientSources: defaultClientSources(),
  })
  const { hub, dbPath } = setup
  driverDir = setup.projDir
  otherDir = setup.otherDir
  t.after(() => hub.close())

  // Create and accept a plan on `driver` to enqueue 5 same-directory hooks.
  const driverPlan = hub.createPlan({
    title: 'Driver Burst Plan',
    project: 'driver',
    initiator: 'alice',
    status: 'pending_review',
  })
  assert.equal(driverPlan.ok, true)
  if (!driverPlan.ok) return
  movePlanToPendingAcceptance(dbPath, driverPlan.plan.id)
  const acceptedDriver = hub.acceptPlan(driverPlan.plan.id, {
    by: { login: 'alice', admin: true },
  })
  assert.equal(acceptedDriver.ok, true)

  // Wait for the first driver hook to start running.
  await waitUntil(() => startedOrder.includes('driver-h1'))

  // Inspect SQLite effects while driver-h1 is blocked:
  // - All 5 hook effects must record normalized cwd.
  // - Exactly 1 driver hook is claimed; the other 4 remain unclaimed (claim_id IS NULL).
  const checkDb = openStore(dbPath)
  try {
    const pendingHooks = checkDb
      .prepare(
        "SELECT id, payload, claim_id FROM effect WHERE kind = 'hook' AND done = 0 ORDER BY id ASC",
      )
      .all() as { id: number; payload: string; claim_id: string | null }[]
    assert.equal(pendingHooks.length, 5)
    for (const row of pendingHooks) {
      const parsed = JSON.parse(row.payload) as { runId?: string; cwd?: string }
      assert.ok(parsed.runId, 'hook effect payload must include runId')
      assert.equal(
        parsed.cwd,
        normalizeHookCwd(driverDir),
        'hook effect payload must record normalized cwd',
      )
    }
    const claimedHooks = pendingHooks.filter((r) => r.claim_id !== null)
    const unclaimedHooks = pendingHooks.filter((r) => r.claim_id === null)
    assert.equal(claimedHooks.length, 1, 'at most 1 same-directory hook may be claimed at once')
    assert.equal(unclaimedHooks.length, 4, 'remaining 4 same-directory hooks must stay unclaimed')
  } finally {
    checkDb.close()
  }

  // While 5 hooks for `driver` are queued/active, a hook for `other` project must claim a slot
  // immediately and complete without waiting for `driver`.
  const otherPlan = hub.createPlan({
    title: 'Other Project Plan',
    project: 'other',
    initiator: 'alice',
    status: 'pending_review',
  })
  assert.equal(otherPlan.ok, true)
  if (!otherPlan.ok) return
  movePlanToPendingAcceptance(dbPath, otherPlan.plan.id)
  const acceptedOther = hub.acceptPlan(otherPlan.plan.id, {
    by: { login: 'alice', admin: true },
  })
  assert.equal(acceptedOther.ok, true)

  // Also trigger an unrelated agent turn while `driver`'s 5 hooks are queued/active.
  const unrelatedTurn: GuiEvent = {
    source: 'gui',
    kind: 'instruct',
    requestId: 'unrelated-turn-1',
    login: 'alice',
    text: 'run unrelated work while driver hooks are queued',
    thread: 'gui:unrelated-turn-1',
  }
  hub.receive(unrelatedTurn)

  await waitUntil(
    () =>
      hub.listHookRuns({ planId: otherPlan.plan.id }).some((r) => r.status === 'succeeded') &&
      hub.tickets().length === 1,
    2_000,
  )
  assert.ok(startedOrder.includes('other-h1'))
  assert.equal(
    startedOrder.filter((id) => id.startsWith('driver-')).length,
    1,
    'only driver-h1 should have started while blocked',
  )

  // Release driver hooks one by one and confirm FIFO order and peak concurrency === 1.
  for (let i = 1; i <= 5; i++) {
    gates.get(`driver-h${i}`)!.resolve()
    if (i < 5) {
      await waitUntil(() => startedOrder.includes(`driver-h${i + 1}`), 2_000)
    }
  }
  await waitUntil(
    () =>
      hub.listHookRuns({ planId: driverPlan.plan.id }).filter((r) => r.status === 'succeeded')
        .length === 5,
    2_000,
  )

  assert.equal(peakInDriver, 1, 'same-directory hooks must never exceed 1 concurrent execution')
  assert.deepEqual(
    startedOrder.filter((id) => id.startsWith('driver-')),
    ['driver-h1', 'driver-h2', 'driver-h3', 'driver-h4', 'driver-h5'],
    'same-directory hooks must execute in FIFO order',
  )

  // Verify retryHookRun also records normalized cwd in the retried hook effect payload.
  const firstRun = hub
    .listHookRuns({ planId: driverPlan.plan.id })
    .find((r) => r.hookId === 'driver-h1')!
  const retryGate = deferred<void>()
  gates.set('driver-h1', retryGate)
  const retried = hub.retryHookRun(firstRun.id, { login: 'alice', admin: true })
  assert.equal(retried.ok, true)
  if (!retried.ok) return

  const retryCheckDb = openStore(dbPath)
  try {
    const rows = retryCheckDb
      .prepare("SELECT payload FROM effect WHERE kind = 'hook' ORDER BY id DESC LIMIT 1")
      .all() as { payload: string }[]
    assert.equal(rows.length, 1)
    const parsed = JSON.parse(rows[0].payload) as { runId?: string; cwd?: string }
    assert.equal(parsed.runId, retried.run.id)
    assert.equal(parsed.cwd, normalizeHookCwd(driverDir))
  } finally {
    retryCheckDb.close()
  }
  retryGate.resolve()
  await hub.drain()
  assert.ok(otherDir.length > 0)
})

test('legacy hook effect rows without cwd fall back to hook_run.cwd for per-directory concurrency gating', async (t) => {
  const firstGate = deferred<void>()
  const started: string[] = []
  let active = 0
  let peak = 0

  const fakeRunner: HookRunnerPort = {
    async run(input) {
      started.push(input.runId)
      active++
      if (active > peak) peak = active
      try {
        if (input.runId === 'hr_legacy_1') await firstGate.promise
        return {
          status: 'succeeded',
          exitCode: 0,
          durationMs: 5,
          summary: 'ok',
          logPath: '',
          contextPath: '',
        }
      } finally {
        active--
      }
    },
    readLog: async () => ({ ok: false, error: 'not found' }),
    close: async () => {},
  }

  const { hub, dbPath, projDir } = makeHub({ hookRunner: fakeRunner })
  t.after(() => hub.close())

  // Seed two legacy hook_run + effect rows (payload has only { runId }, no cwd),
  // with unnormalized trailing slash on the second row to verify normalization.
  const now = 1_700_000_000_000
  const seedDb = openStore(dbPath)
  try {
    tx(seedDb, () => {
      insertHookRun(seedDb, {
        id: 'hr_legacy_1',
        hookId: 'legacy-1',
        hookName: 'Legacy 1',
        sourceScope: 'project',
        event: 'plan.completed',
        entityType: 'plan',
        entityId: '1',
        command: 'echo legacy-1',
        cwd: projDir,
        timeoutMs: 5_000,
        visibility: 'silent',
        status: 'pending',
        triggeredBy: 'alice',
        createdAt: now,
      })
      insertHookRun(seedDb, {
        id: 'hr_legacy_2',
        hookId: 'legacy-2',
        hookName: 'Legacy 2',
        sourceScope: 'project',
        event: 'plan.completed',
        entityType: 'plan',
        entityId: '1',
        command: 'echo legacy-2',
        cwd: `${projDir}/`,
        timeoutMs: 5_000,
        visibility: 'silent',
        status: 'pending',
        triggeredBy: 'alice',
        createdAt: now + 1,
      })
      insertEffect(seedDb, 'hook', { runId: 'hr_legacy_1' }, now, EFFECT_PRIORITY.normal)
      insertEffect(seedDb, 'hook', { runId: 'hr_legacy_2' }, now, EFFECT_PRIORITY.normal)
    })
  } finally {
    seedDb.close()
  }

  // Wake scheduler via a lightweight hub mutation.
  hub.recordDecision({ kind: 'decided', topic: 'wake-legacy-hooks', quote: 'wake', by: 'alice' })
  await waitUntil(() => started.includes('hr_legacy_1'), 2_000)

  // Verify legacy hook 2 stays unclaimed while legacy hook 1 is active.
  const inspectDb = openStore(dbPath)
  try {
    const rows = inspectDb
      .prepare(
        "SELECT payload, claim_id FROM effect WHERE kind = 'hook' AND done = 0 ORDER BY id ASC",
      )
      .all() as { payload: string; claim_id: string | null }[]
    assert.equal(rows.length, 2)
    assert.notEqual(rows[0].claim_id, null, 'first legacy hook must be claimed')
    assert.equal(
      rows[1].claim_id,
      null,
      'second legacy hook in same normalized directory must stay unclaimed',
    )
  } finally {
    inspectDb.close()
  }

  firstGate.resolve()
  await waitUntil(() => started.includes('hr_legacy_2'), 2_000)
  await hub.drain()
  assert.equal(peak, 1, 'legacy same-directory hooks must not execute concurrently')
  assert.deepEqual(started, ['hr_legacy_1', 'hr_legacy_2'])
})

test('normalizeHookCwd aligns symlinked paths via realpathSync including missing leaves under symlinked parents', () => {
  const base = tempDir('sa-hook-norm-')
  const realDir = join(base, 'real-proj')
  mkdirSync(realDir, { recursive: true })
  const linkDir = join(base, 'link-proj')
  symlinkSync(realDir, linkDir)

  assert.equal(normalizeHookCwd(linkDir), normalizeHookCwd(realDir))
  assert.equal(normalizeHookCwd(`${linkDir}/`), normalizeHookCwd(realDir))

  const missingViaLink = join(linkDir, 'new-sub')
  const missingViaReal = join(realDir, 'new-sub')
  assert.equal(normalizeHookCwd(missingViaLink), normalizeHookCwd(missingViaReal))
  assert.equal(normalizeHookCwd(`${missingViaLink}/child/..`), normalizeHookCwd(missingViaReal))

  const nestedViaLink = join(linkDir, 'new-sub', 'deep', 'leaf')
  const nestedViaReal = join(realDir, 'new-sub', 'deep', 'leaf')
  assert.equal(normalizeHookCwd(nestedViaLink), normalizeHookCwd(nestedViaReal))
})

test('getHookRunCwdById selects cwd directly without parsing JSON columns', () => {
  const db = openStore(':memory:')
  try {
    tx(db, () => {
      insertHookRun(db, {
        id: 'hr_cwd_only',
        hookId: 'h1',
        hookName: 'H1',
        sourceScope: 'project',
        event: 'plan.completed',
        entityType: 'plan',
        entityId: '1',
        command: 'echo ok',
        cwd: '/tmp/example-cwd',
        timeoutMs: 5_000,
        visibility: 'silent',
        status: 'pending',
        triggeredBy: 'alice',
        createdAt: 1_700_000_000_000,
      })
      db.prepare("UPDATE hook_run SET context_json = '{not-valid-json' WHERE id = ?").run(
        'hr_cwd_only',
      )
    })
    assert.equal(getHookRunCwdById(db, 'hr_cwd_only'), '/tmp/example-cwd')
    assert.equal(getHookRunCwdById(db, 'hr_missing'), undefined)
  } finally {
    db.close()
  }
})

test('enqueuePlanHooksInTx persists identical context_json for skipped and pending hooks across step tickets, ad-hoc tickets, missing titles, and null phases', () => {
  const db = openStore(':memory:')
  const now = 1_700_000_000_000
  const projPath = '/tmp/driver-proj'
  const projects: ProjectConfig[] = [
    { id: 'prj_orchestrator', name: 'driver', kind: 'local', path: projPath },
  ]
  const hooks: HookConfig[] = [
    {
      id: 'h-pending',
      name: 'Pending Hook',
      enabled: true,
      scope: 'project',
      projectId: 'prj_orchestrator',
      project: 'driver',
      on: ['plan.completed'],
      priority: 10,
      action: { type: 'command', command: 'echo pending', cwd: 'project', timeoutMs: 5_000 },
      visibility: 'summary',
      vars: { env: 'prod', shared: 'a' },
    },
    {
      id: 'h-user-skip',
      name: 'Skipped Hook',
      enabled: true,
      scope: 'global',
      on: ['plan.completed'],
      priority: 20,
      action: { type: 'command', command: 'echo skip', cwd: 'hub_dir', timeoutMs: 5_000 },
      visibility: 'silent',
      vars: { shared: 'b' },
    },
    {
      id: 'h-disabled',
      name: 'Disabled Hook',
      enabled: false,
      scope: 'global',
      on: ['plan.completed'],
      priority: 30,
      action: { type: 'command', command: 'echo disabled', cwd: 'hub_dir', timeoutMs: 5_000 },
      visibility: 'silent',
    },
  ]

  try {
    const planId = tx(db, () => {
      const id = insertPlan(db, {
        sessionId: 'ps_ctx_test',
        slug: 'ctx-fidelity-plan',
        title: 'Context Fidelity Plan',
        summary: 'Verify byte-identical context_json',
        bodyMarkdown: '# Plan',
        status: PLAN_STATUS_CODE.completed,
        projectId: 'prj_orchestrator',
        projectName: 'driver',
        authorRole: null,
        orchestratorRoleId: null,
        orchestratorRole: null,
        planningTicketId: null,
        initiator: 'alice',
        syncToProjectFile: false,
        createdAt: now,
        updatedAt: now,
      })

      replacePlanStepsAndDeps(db, id, [
        {
          stepKey: 'step-1',
          title: 'Step One',
          description: 'First step',
          role: 'coder',
          dependsOn: [],
        },
        {
          stepKey: 'step-2',
          title: 'Step Two',
          description: 'Second step',
          role: 'coder',
          dependsOn: [],
        },
      ])
      const step1 = getPlanStepByKey(db, id, 'step-1')!
      const step2 = getPlanStepByKey(db, id, 'step-2')!

      const baseTicket = {
        mandate: { kind: 'explicit' },
        channel: { source: 'gui', threadId: 'th-1' },
        placement: {
          capability: 'coder.high',
          dataClass: 'internal',
          initiator: 'alice',
          source: 'gui',
        },
        planId: id,
      }

      // 1. Step ticket with explicit phase and title.
      insertTicket(db, {
        ...baseTicket,
        id: 't_step_titled',
        shortName: 'step-1',
        planStepId: step1.id,
        createdAt: now + 1,
      })
      bindPlanStepTicket(db, step1.id, 't_step_titled')
      updateTicketPhase(db, 't_step_titled', 'person/review')
      setState(db, 'ticket_title:t_step_titled', 'Implement batch lookup')

      // 2. Step ticket with null phase, ended, and missing title.
      insertTicket(db, {
        ...baseTicket,
        id: 't_step_ended',
        shortName: 'step-2',
        planStepId: step2.id,
        createdAt: now + 2,
      })
      bindPlanStepTicket(db, step2.id, 't_step_ended')
      markTicketEnded(db, 't_step_ended', 'completed')

      // 3. Ad-hoc ticket with null phase, archived, and title.
      insertTicket(db, {
        ...baseTicket,
        id: 't_adhoc_archived',
        shortName: 'adhoc-1',
        createdAt: now + 3,
      })
      markTicketArchived(db, 't_adhoc_archived', { by: 'alice', at: now + 3 })
      setState(db, 'ticket_title:t_adhoc_archived', 'Ad-hoc cleanup')

      // 4. Ad-hoc ticket with null phase, live (working fallback), and missing title.
      insertTicket(db, {
        ...baseTicket,
        id: 't_adhoc_working',
        shortName: 'adhoc-2',
        createdAt: now + 4,
      })

      upsertPlanTarget(db, {
        planId: id,
        key: 'ws-main',
        path: '/tmp/ws-main',
        kind: 'workspace',
        note: 'Main repo',
        baseline: { method: 'git', ref: 'abc123', capturedAt: now },
        createdBy: 'alice',
        now,
      })
      upsertPlanTarget(db, {
        planId: id,
        key: 'tmp-out',
        path: '/tmp/out',
        kind: 'output',
        createdBy: 'alice',
        now: now + 1,
      })

      upsertPlanHook(db, {
        id: 'h-agent-unapproved',
        planId: id,
        kind: 'custom',
        name: 'Agent Hook',
        enabled: true,
        on: ['plan.completed'],
        priority: 25,
        command: 'echo agent',
        cwd: 'project',
        timeoutMs: 5_000,
        visibility: 'summary',
        vars: { agentVar: '1' },
        source: 'agent',
        approved: false,
        createdAt: now,
        updatedAt: now,
      })

      return id
    })

    // Verify listPlanTickets and listPlanTicketsForPlans both expose phase consistently.
    const singlePlanTickets = listPlanTickets(db, planId)
    const batchPlanTickets = listPlanTicketsForPlans(db, [planId]).get(planId)
    assert.deepEqual(batchPlanTickets, singlePlanTickets)
    assert.deepEqual(
      singlePlanTickets.map((t) => [t.id, t.phase]),
      [
        ['t_step_titled', 'person/review'],
        ['t_step_ended', null],
        ['t_adhoc_archived', null],
        ['t_adhoc_working', null],
      ],
    )

    const planRow = getPlanById(db, planId)!
    const res = tx(db, () =>
      enqueuePlanHooksInTx(
        { db, now: () => now, projects, lifecycleHooks: hooks, hubDir: '/tmp/hub' },
        planRow,
        'plan.completed',
        { by: 'alice', skipHookIds: ['h-user-skip'] },
      ),
    )

    assert.equal(res.enqueuedRunIds.length, 1)
    assert.equal(res.skippedRunIds.length, 2)

    const rows = db
      .prepare('SELECT id, hook_id, status, context_json FROM hook_run WHERE plan_id = ?')
      .all(planId) as { id: string; hook_id: string; status: string; context_json: string }[]
    const byHookId = new Map(rows.map((r) => [r.hook_id, r]))
    assert.equal(byHookId.has('h-disabled'), false)

    const sharedExpected = {
      plan: {
        id: planId,
        slug: 'ctx-fidelity-plan',
        title: 'Context Fidelity Plan',
        status: 'completed',
        initiator: 'alice',
      },
      project: {
        id: 'prj_orchestrator',
        name: 'driver',
        kind: 'local',
        dir: projPath,
      },
      tickets: [
        {
          id: 't_step_titled',
          stepKey: 'step-1',
          phase: 'person/review',
          title: 'Implement batch lookup',
        },
        {
          id: 't_step_ended',
          stepKey: 'step-2',
          phase: 'ended',
        },
        {
          id: 't_adhoc_archived',
          phase: 'archived',
          title: 'Ad-hoc cleanup',
        },
        {
          id: 't_adhoc_working',
          phase: 'working',
        },
      ],
      targets: [
        {
          key: 'ws-main',
          path: '/tmp/ws-main',
          kind: 'workspace' as const,
          note: 'Main repo',
          baseline: { method: 'git', ref: 'abc123', capturedAt: now },
        },
        {
          key: 'tmp-out',
          path: '/tmp/out',
          kind: 'output' as const,
        },
      ],
    }

    const expectedByHook: Record<
      string,
      { status: string; hookName: string; vars: Record<string, string> }
    > = {
      'h-pending': {
        status: 'pending',
        hookName: 'Pending Hook',
        vars: { env: 'prod', shared: 'a' },
      },
      'h-user-skip': { status: 'skipped', hookName: 'Skipped Hook', vars: { shared: 'b' } },
      'h-agent-unapproved': { status: 'skipped', hookName: 'Agent Hook', vars: { agentVar: '1' } },
    }

    for (const [hookId, exp] of Object.entries(expectedByHook)) {
      const row = byHookId.get(hookId)!
      assert.equal(row.status, exp.status)
      const expectedPayload: HookContextPayload = {
        hookId,
        hookName: exp.hookName,
        runId: row.id,
        event: 'plan.completed',
        triggeredAt: now,
        triggeredBy: 'alice',
        plan: sharedExpected.plan,
        project: sharedExpected.project,
        tickets: sharedExpected.tickets,
        targets: sharedExpected.targets,
        vars: exp.vars,
      }
      assert.equal(row.context_json, JSON.stringify(expectedPayload))
    }
  } finally {
    db.close()
  }
})

test('enqueuePlanHooksInTx executes constant read queries across ticket and hook counts and skips context reads when no hooks are runnable', () => {
  const now = 1_700_000_000_000
  const projPath = '/tmp/driver-bench'
  const projects: ProjectConfig[] = [
    { id: 'prj_orchestrator', name: 'driver', kind: 'local', path: projPath },
  ]

  function makeHooks(count: number, opts?: { enabled?: boolean; command?: string }): HookConfig[] {
    return Array.from({ length: count }, (_, i) => ({
      id: `hook-${i}`,
      name: `Hook ${i}`,
      enabled: opts?.enabled ?? true,
      scope: 'global' as const,
      on: ['plan.completed' as const],
      priority: 10 + i,
      action: {
        type: 'command' as const,
        command: opts?.command ?? `echo hook-${i}`,
        cwd: 'project',
        timeoutMs: 5_000,
      },
      visibility: 'silent' as const,
      vars: { idx: String(i) },
    }))
  }

  function measureReads(ticketCount: number, hooks: HookConfig[]) {
    const db = openStore(':memory:')
    try {
      const planId = tx(db, () => {
        const id = insertPlan(db, {
          sessionId: `ps_q_${ticketCount}_${hooks.length}`,
          slug: `plan-${ticketCount}-${hooks.length}`,
          title: `Plan ${ticketCount}`,
          summary: '',
          bodyMarkdown: '',
          status: PLAN_STATUS_CODE.completed,
          projectId: 'prj_orchestrator',
          projectName: 'driver',
          authorRole: null,
          orchestratorRoleId: null,
          orchestratorRole: null,
          planningTicketId: null,
          initiator: 'alice',
          syncToProjectFile: false,
          createdAt: now,
          updatedAt: now,
        })
        if (ticketCount > 0) {
          replacePlanStepsAndDeps(db, id, [
            {
              stepKey: 'step-0',
              title: 'Step 0',
              description: 'First step',
              role: 'coder',
              dependsOn: [],
            },
          ])
        }
        const firstStep = ticketCount > 0 ? getPlanStepByKey(db, id, 'step-0') : undefined
        for (let i = 0; i < ticketCount; i++) {
          const tid = `t_${i}`
          insertTicket(db, {
            id: tid,
            shortName: `t-${i}`,
            mandate: { kind: 'explicit' },
            channel: { source: 'gui', threadId: `th-${i}` },
            placement: {
              capability: 'coder.high',
              dataClass: 'internal',
              initiator: 'alice',
              source: 'gui',
            },
            planId: id,
            ...(i === 0 && firstStep ? { planStepId: firstStep.id } : {}),
            createdAt: now + i,
          })
          if (i === 0 && firstStep) bindPlanStepTicket(db, firstStep.id, tid)
          updateTicketPhase(db, tid, 'working')
          setState(db, `ticket_title:${tid}`, `Ticket ${i}`)
        }
        return id
      })

      const planRow = getPlanById(db, planId)!
      const selectSqls: string[] = []
      const origPrepare = db.prepare.bind(db)
      db.prepare = ((sql: string) => {
        if (/^\s*SELECT\b/i.test(sql)) selectSqls.push(sql)
        return origPrepare(sql)
      }) as typeof db.prepare

      let result: ReturnType<typeof enqueuePlanHooksInTx>
      try {
        result = tx(db, () =>
          enqueuePlanHooksInTx(
            { db, now: () => now, projects, lifecycleHooks: hooks, hubDir: '/tmp/hub' },
            planRow,
            'plan.completed',
            { by: 'alice' },
          ),
        )
      } finally {
        db.prepare = origPrepare
      }

      return { selectSqls, result }
    } finally {
      db.close()
    }
  }

  // Disabled or blank-command hooks must run zero context queries (only plan_hook + plan_hook_context).
  const disabledRun = measureReads(25, [
    ...makeHooks(2, { enabled: false }),
    ...makeHooks(1, { enabled: true, command: '   ' }),
  ])
  assert.equal(disabledRun.result.enqueuedRunIds.length, 0)
  assert.equal(disabledRun.result.skippedRunIds.length, 0)
  assert.equal(disabledRun.selectSqls.length, 2)
  assert.equal(
    disabledRun.selectSqls.some((s) => /\b(plan_step|ticket|hub_state|plan_target)\b/i.test(s)),
    false,
  )

  // Zero tickets skips the hub_state batch lookup completely.
  const zeroTicketsRun = measureReads(0, makeHooks(3))
  assert.equal(zeroTicketsRun.result.enqueuedRunIds.length, 3)
  assert.equal(
    zeroTicketsRun.selectSqls.some((s) => /\bhub_state\b/i.test(s)),
    false,
  )

  // 51 tickets x 3 hooks and 100 tickets x 5 hooks execute the exact same constant number of SELECTs.
  const run51x3 = measureReads(51, makeHooks(3))
  const run100x5 = measureReads(100, makeHooks(5))
  assert.equal(run51x3.result.enqueuedRunIds.length, 3)
  assert.equal(run100x5.result.enqueuedRunIds.length, 5)
  assert.equal(run51x3.selectSqls.length, 7)
  assert.equal(run100x5.selectSqls.length, 7)
})

test('ControlEngine.hooks (sa_hooks) enforces L2 confirmation for all writes, merges partial upserts, detects stale updates, scopes reads, retries runs, and sa_ui navigates to hooks', async () => {
  const dir = tempDir('sa-hooks-control-')
  const projDir = join(dir, 'driver')
  mkdirSync(projDir, { recursive: true })
  const dbPath = join(dir, 'hub.db')
  const changedSnapshots: HookConfig[][] = []
  let boundEngine!: SessionEngine
  const mainSession: MainSession = {
    bind(e) {
      boundEngine = e
    },
    async route() {
      return []
    },
  }
  const hookRunner = new ShellHookRunner({ hooksDir: join(dir, '.hooks') })
  const projects: ProjectConfig[] = [
    { id: 'prj_orchestrator', name: 'driver', kind: 'local', path: projDir },
    { id: 'prj_other', name: 'other', kind: 'local', path: join(dir, 'other') },
  ]
  const initialHooks: HookConfig[] = [
    {
      id: 'global-note',
      name: 'Global Hook',
      enabled: true,
      scope: 'global',
      on: ['plan.cancelled'],
      priority: 50,
      action: { type: 'command', command: 'echo global-hook', cwd: 'hub_dir', timeoutMs: 5_000 },
      visibility: 'summary',
    },
    {
      id: 'proj-echo',
      name: 'Project Hook',
      enabled: true,
      scope: 'project',
      projectId: 'prj_orchestrator',
      project: 'driver',
      on: ['plan.completed'],
      priority: 100,
      action: { type: 'command', command: 'echo proj-hook', cwd: 'project', timeoutMs: 5_000 },
      visibility: 'summary',
    },
  ]

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession,
    executor: new Runner({
      agent: new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }]),
      workRoot: join(dir, 'work'),
      profiles: [
        {
          id: 'w-coder',
          agent: 'claude_code',
          provider: { name: 'anthropic', kind: 'approved_saas' },
          satisfies: ['coder.high'],
          capabilities: ['tools:write'],
        },
      ],
    }),
    roles: ROLES,
    projects,
    hooks: initialHooks,
    onHooksChanged: (next) => changedSnapshots.push(next),
    hookRunner,
    now: () => 1_700_000_000_000,
  })
  hub.users.add('alice', { admin: true })
  hub.users.add('bob', { admin: false })
  // Even under auto confirm mode, every sa_hooks write must still require an L2 proposal card.
  hub.apiDeps.setControlConfirmMode('alice', 'auto')

  try {
    const aliceGui: GuiEvent = {
      source: 'gui',
      kind: 'instruct',
      requestId: 'hooks-alice-1',
      login: 'alice',
      text: '配置生命周期钩子',
      clientSessionId: 'win-alice',
    }
    const bobGui: GuiEvent = {
      source: 'gui',
      kind: 'instruct',
      requestId: 'hooks-bob-1',
      login: 'bob',
      text: '查看生命周期钩子',
      clientSessionId: 'win-bob',
    }
    hub.receive(aliceGui)
    hub.receive(bobGui)
    const aliceTid = 'gui:instruct:hooks-alice-1'
    const bobTid = 'gui:instruct:hooks-bob-1'
    const ctrl = boundEngine.control!

    // list with global / @project filters works for admin and non-admin.
    const allList = await ctrl.hooks(aliceTid, { action: 'list' })
    assert.equal(allList.ok, true)
    assert.equal(allList.configurable, true)
    assert.equal(allList.total, 2)

    const globalList = await ctrl.hooks(bobTid, { action: 'list', scope: 'global' })
    assert.equal(globalList.ok, true)
    assert.deepEqual(
      (globalList.hooks as HookConfig[]).map((h) => h.id),
      ['global-note'],
    )

    const driverList = await ctrl.hooks(bobTid, { action: 'list', project: '@driver' })
    assert.equal(driverList.ok, true)
    assert.deepEqual(
      (driverList.hooks as HookConfig[]).map((h) => h.id),
      ['proj-echo'],
    )

    // Non-admin writes are rejected with ADMIN_ONLY (403).
    assert.equal(
      (
        await ctrl.hooks(bobTid, {
          action: 'upsert',
          id: 'bob-hook',
          name: 'Bob Hook',
          scope: 'global',
          on: ['plan.completed'],
          command: 'echo no',
        })
      ).code,
      'ADMIN_ONLY',
    )
    assert.equal(
      (await ctrl.hooks(bobTid, { action: 'delete', id: 'proj-echo' })).code,
      'ADMIN_ONLY',
    )
    assert.equal(
      (await ctrl.hooks(bobTid, { action: 'retry', runId: 'hr_none' })).code,
      'ADMIN_ONLY',
    )

    // Admin upsert ALWAYS creates an L2 proposal (never auto-applies even in auto mode).
    const upsertRes = await ctrl.hooks(aliceTid, {
      action: 'upsert',
      id: 'release-slot',
      name: 'Release Slot',
      scope: 'project',
      project: '@driver',
      on: ['plan.completed'],
      command: 'echo released',
      vars: { MODE: 'safe' },
    })
    assert.equal(upsertRes.ok, true)
    assert.equal(upsertRes.status, 'proposal_created')
    const prop = upsertRes.proposal as { proposalId: string; riskLevel: string; status: string }
    assert.equal(prop.riskLevel, 'L2')
    assert.equal(prop.status, 'pending')
    assert.equal(changedSnapshots.length, 0)

    const confirmedUpsert = await ctrl.confirmProposal(prop.proposalId, {
      login: 'alice',
      admin: true,
    })
    assert.equal(confirmedUpsert.ok, true)
    if (confirmedUpsert.ok) {
      assert.equal(confirmedUpsert.receipt?.navSection, 'hooks')
    }
    assert.equal(changedSnapshots.length, 1)
    assert.ok(hub.listHooks().some((h) => h.id === 'release-slot' && h.vars?.MODE === 'safe'))

    // Partial upsert merges over existing fields and detects concurrent modification as stale.
    const partialRes = await ctrl.hooks(aliceTid, {
      action: 'upsert',
      id: 'release-slot',
      enabled: false,
    })
    assert.equal(partialRes.status, 'proposal_created')
    const partialProp = partialRes.proposal as {
      proposalId: string
      diff: { after: HookConfig }
    }
    assert.equal(partialProp.diff.after.name, 'Release Slot')
    assert.equal(partialProp.diff.after.action.command, 'echo released')
    assert.equal(partialProp.diff.after.enabled, false)

    // Mutate hooks concurrently before confirming the partial proposal.
    hub.apiDeps.saveHook('alice', {
      ...hub.listHooks().find((h) => h.id === 'global-note')!,
      name: 'Global Hook Updated',
    })
    const staleConfirm = await ctrl.confirmProposal(partialProp.proposalId, {
      login: 'alice',
      admin: true,
    })
    assert.equal(staleConfirm.ok, false)
    if (!staleConfirm.ok) {
      assert.equal(staleConfirm.code, 'PROPOSAL_STALE')
      assert.equal(staleConfirm.proposal?.status, 'stale')
    }

    // Create & accept a plan owned by alice to produce a real hook run.
    const planRes = hub.apiDeps.createPlan({
      title: 'Control Hooks Plan',
      project: 'driver',
      initiator: 'alice',
      createdBy: 'alice',
    })
    assert.equal(planRes.ok, true)
    const planId = planRes.plan.id
    movePlanToPendingAcceptance(dbPath, planId)
    const accRes = hub.apiDeps.acceptPlan(planId, { by: { login: 'alice', admin: true } })
    assert.equal(accRes.ok, true)
    const finished = await waitForRuns(
      hub,
      (list) => list.filter((r) => r.planId === planId && r.status === 'succeeded').length === 2,
    )
    const targetRun = finished.find((r) => r.planId === planId && r.hookId === 'release-slot')!
    assert.ok(targetRun)

    // runs & run_log RBAC: admin sees run and log; bob sees 0 runs and gets 403 on run_log.
    const adminRuns = await ctrl.hooks(aliceTid, { action: 'runs', project: '@driver', limit: 10 })
    assert.equal(adminRuns.ok, true)
    assert.ok((adminRuns.runs as Array<{ id: string }>).some((r) => r.id === targetRun.id))

    const bobRuns = await ctrl.hooks(bobTid, { action: 'runs', project: '@driver', limit: 10 })
    assert.equal(bobRuns.ok, true)
    assert.equal(bobRuns.total, 0)

    const adminLog = await ctrl.hooks(aliceTid, { action: 'run_log', runId: targetRun.id })
    assert.equal(adminLog.ok, true)
    assert.match(String(adminLog.content), /released/)

    const bobLog = await ctrl.hooks(bobTid, { action: 'run_log', runId: targetRun.id })
    assert.equal(bobLog.ok, false)
    assert.equal(bobLog.status, 403)

    // retry ALWAYS creates an L2 proposal; confirming executes a retried run.
    const retryPropRes = await ctrl.hooks(aliceTid, { action: 'retry', runId: targetRun.id })
    assert.equal(retryPropRes.ok, true)
    assert.equal(retryPropRes.status, 'proposal_created')
    const retryProp = retryPropRes.proposal as { proposalId: string; riskLevel: string }
    assert.equal(retryProp.riskLevel, 'L2')
    const retryConfirm = await ctrl.confirmProposal(retryProp.proposalId, {
      login: 'alice',
      admin: true,
    })
    assert.equal(retryConfirm.ok, true)
    if (retryConfirm.ok) {
      assert.equal(retryConfirm.receipt?.navSection, 'hooks')
    }
    const retried = await waitForRuns(
      hub,
      (list) =>
        list.filter(
          (r) => r.planId === planId && r.retryOfRunId === targetRun.id && r.status === 'succeeded',
        ).length === 1,
    )
    assert.ok(retried.some((r) => r.retryOfRunId === targetRun.id))

    // delete ALWAYS creates an L2 proposal; confirming deletes the hook with navSection: 'hooks'.
    const delRes = await ctrl.hooks(aliceTid, { action: 'delete', id: 'release-slot' })
    assert.equal(delRes.ok, true)
    assert.equal(delRes.status, 'proposal_created')
    const delProp = delRes.proposal as { proposalId: string; riskLevel: string }
    assert.equal(delProp.riskLevel, 'L2')
    const delConfirm = await ctrl.confirmProposal(delProp.proposalId, {
      login: 'alice',
      admin: true,
    })
    assert.equal(delConfirm.ok, true)
    if (delConfirm.ok) {
      assert.equal(delConfirm.receipt?.navSection, 'hooks')
    }
    assert.equal(
      hub.listHooks().some((h) => h.id === 'release-slot'),
      false,
    )

    // sa_ui navigate accepts section: 'hooks'.
    const navRes = await ctrl.ui(aliceTid, { action: 'navigate', section: 'hooks' })
    assert.equal(navRes.ok, true)
    assert.equal(navRes.section, 'hooks')
  } finally {
    await hub.close?.()
  }
})

test('POST /api/v1/hooks/test enforces admin gating, injects SUPERAGENT_HOOK_DRY_RUN=1, handles errors/timeouts, and leaves zero DB or temp-file side effects', async () => {
  const { readdirSync } = await import('node:fs')
  const savedHook: HookConfig = {
    id: 'dry-run-echo',
    name: 'Dry Run Echo',
    enabled: true,
    scope: 'project',
    projectId: 'prj_orchestrator',
    project: 'driver',
    on: ['plan.completed'],
    priority: 50,
    action: {
      type: 'command',
      command:
        'printf "dry=%s slug=%s id=%s secret=%s\\n" "$SUPERAGENT_HOOK_DRY_RUN" "$SA_PLAN_SLUG" "$SA_PLAN_ID" "$SUPERAGENT_TEST_LEAK"; printf "warn-line\\n" >&2',
      cwd: 'project',
      timeoutMs: 10_000,
    },
    visibility: 'summary',
    vars: { mode: 'check' },
  }

  const prevLeak = process.env.SUPERAGENT_TEST_LEAK
  const prevDry = process.env.SUPERAGENT_HOOK_DRY_RUN
  process.env.SUPERAGENT_TEST_LEAK = 'should-be-stripped'
  process.env.SUPERAGENT_HOOK_DRY_RUN = 'inherited-should-be-stripped'

  const { hub, dir, projDir, hookRunner } = makeHub({ hooks: [savedHook] })
  const adminToken = hub.users.add('alice', { admin: true })
  const memberToken = hub.users.add('bob', { admin: false })
  const roToken = hub.users.add('ops-ro', { admin: false, scope: 'readonly_debug' })
  const srv = await startApi(hub)

  try {
    // 1. Admin gating: non-admin & readonly_debug are rejected with 403.
    const memberRes = await srv.api('hooks/test', memberToken, { id: 'dry-run-echo' })
    assert.equal(memberRes.status, 403)
    const roRes = await srv.api('hooks/test', roToken, { id: 'dry-run-echo' })
    assert.equal(roRes.status, 403)

    // 2. Request validation: missing id/hook -> 400; unknown id -> 404; invalid event / non-string event / array hook -> 400.
    const emptyRes = await srv.api('hooks/test', adminToken, {})
    assert.equal(emptyRes.status, 400)
    const missingRes = await srv.api('hooks/test', adminToken, { id: 'does-not-exist' })
    assert.equal(missingRes.status, 404)
    const badEventRes = await srv.api('hooks/test', adminToken, {
      id: 'dry-run-echo',
      event: 'plan.invalid',
    })
    assert.equal(badEventRes.status, 400)
    const nonStringEventRes = await srv.api('hooks/test', adminToken, {
      id: 'dry-run-echo',
      event: 123,
    })
    assert.equal(nonStringEventRes.status, 400)
    const arrayHookRes = await srv.api('hooks/test', adminToken, {
      hook: [],
    })
    assert.equal(arrayHookRes.status, 400)
    const primitiveHookRes = await srv.api('hooks/test', adminToken, {
      hook: 'not-an-object',
    })
    assert.equal(primitiveHookRes.status, 400)

    // 3. Saved hook dry-run succeeds with SUPERAGENT_HOOK_DRY_RUN=1, synthetic plan #0, separate stdout/stderr.
    const passRes = await srv.api('hooks/test', adminToken, {
      id: 'dry-run-echo',
      event: 'plan.completed',
    })
    assert.equal(passRes.status, 200)
    assert.equal(passRes.data.result.ok, true)
    assert.equal(passRes.data.result.status, 'succeeded')
    assert.equal(passRes.data.result.exitCode, 0)
    assert.equal(passRes.data.result.timedOut, false)
    assert.equal(passRes.data.result.cwd, projDir)
    assert.equal(passRes.data.result.stdout.trim(), 'dry=1 slug=dry-run-sample id=0 secret=')
    assert.equal(passRes.data.result.stderr.trim(), 'warn-line')

    // 4. Draft hook with invalid cwd returns failed result (no crash, no DB rows).
    const badCwdRes = await srv.api('hooks/test', adminToken, {
      hook: {
        id: 'draft-bad-cwd',
        name: 'Bad CWD',
        enabled: true,
        scope: 'global',
        on: ['plan.completed'],
        priority: 100,
        action: {
          type: 'command',
          command: 'echo hi',
          cwd: join(dir, 'nonexistent-subdir'),
          timeoutMs: 5_000,
        },
        visibility: 'summary',
      },
    })
    assert.equal(badCwdRes.status, 200)
    assert.equal(badCwdRes.data.result.ok, false)
    assert.equal(badCwdRes.data.result.status, 'failed')
    assert.equal(badCwdRes.data.result.timedOut, false)
    assert.match(badCwdRes.data.result.error, /working directory not found/i)

    // 5. Draft hook with non-zero exit code reports exitCode and stderr.
    const failRes = await srv.api('hooks/test', adminToken, {
      hook: {
        id: 'draft-fail',
        name: 'Draft Fail',
        enabled: true,
        scope: 'global',
        on: ['plan.cancelled'],
        priority: 100,
        action: {
          type: 'command',
          command: 'echo out-msg; echo err-msg >&2; exit 42',
          cwd: 'hub_dir',
          timeoutMs: 5_000,
        },
        visibility: 'summary',
      },
    })
    assert.equal(failRes.status, 200)
    assert.equal(failRes.data.result.ok, false)
    assert.equal(failRes.data.result.status, 'failed')
    assert.equal(failRes.data.result.exitCode, 42)
    assert.equal(failRes.data.result.timedOut, false)
    assert.equal(failRes.data.result.stdout.trim(), 'out-msg')
    assert.equal(failRes.data.result.stderr.trim(), 'err-msg')

    // 6. Draft hook timeout reporting.
    const timeoutRes = await srv.api('hooks/test', adminToken, {
      hook: {
        id: 'draft-timeout',
        name: 'Draft Timeout',
        enabled: true,
        scope: 'global',
        on: ['plan.completed'],
        priority: 100,
        action: {
          type: 'command',
          command: 'echo starting; sleep 10',
          cwd: 'hub_dir',
          timeoutMs: 1_000,
        },
        visibility: 'summary',
      },
    })
    assert.equal(timeoutRes.status, 200)
    assert.equal(timeoutRes.data.result.ok, false)
    assert.equal(timeoutRes.data.result.status, 'timed_out')
    assert.equal(timeoutRes.data.result.timedOut, true)
    assert.match(timeoutRes.data.result.error, /timed out/i)

    // 7. Zero DB side effects and temporary dry-run files cleaned up.
    assert.deepEqual(hub.listHookRuns({ limit: 50 }), [])
    const hooksDir = join(dir, '.hooks')
    const leftoverFiles = existsSync(hooksDir) ? readdirSync(hooksDir) : []
    assert.deepEqual(leftoverFiles, [])

    // 8. Normal (non-dry-run) ShellHookRunner.run does NOT inject SUPERAGENT_HOOK_DRY_RUN.
    const normalRes = await hookRunner.run({
      runId: 'normal_check_1',
      hookId: 'dry-run-echo',
      event: 'plan.completed',
      command: 'printf "dry=%s\\n" "$SUPERAGENT_HOOK_DRY_RUN"',
      cwd: projDir,
      timeoutMs: 5_000,
      context: {
        hookId: 'dry-run-echo',
        hookName: 'Dry Run Echo',
        runId: 'normal_check_1',
        event: 'plan.completed',
        triggeredAt: 1_700_000_000_000,
        triggeredBy: 'alice',
        plan: { id: 1, slug: 'real-plan', title: 'Real', status: 'completed', initiator: 'alice' },
        project: null,
        tickets: [],
        targets: [],
        vars: {},
      },
    })
    assert.equal(normalRes.status, 'succeeded')
    assert.equal(normalRes.stdout?.trim(), 'dry=')
    assert.equal(normalRes.timedOut, false)
  } finally {
    if (prevLeak === undefined) delete process.env.SUPERAGENT_TEST_LEAK
    else process.env.SUPERAGENT_TEST_LEAK = prevLeak
    if (prevDry === undefined) delete process.env.SUPERAGENT_HOOK_DRY_RUN
    else process.env.SUPERAGENT_HOOK_DRY_RUN = prevDry
    await srv.close()
    await hub.close?.()
  }
})

test('hooks/test scrubs CODEX_API_KEY, truncates >32 KiB UTF-8 output without writing .log, rejects unresolved project scope, and cleans contextPath on throw', async () => {
  const { readdirSync, writeFileSync: writeFsSync } = await import('node:fs')
  const prevCodex = process.env.CODEX_API_KEY
  process.env.CODEX_API_KEY = 'sk-codex-secret-should-be-stripped'

  const { hub, dir, hookRunner } = makeHub({ projects: [] })
  const adminToken = hub.users.add('alice', { admin: true })
  const srv = await startApi(hub)

  try {
    // 1. scope: 'project' with empty c.projects returns HTTP 400 (no silent fallback to hubDir).
    const emptyProjRes = await srv.api('hooks/test', adminToken, {
      hook: {
        id: 'proj-no-projects',
        name: 'Proj Hook',
        enabled: true,
        scope: 'project',
        project: 'missing-proj',
        on: ['plan.completed'],
        priority: 100,
        action: { type: 'command', command: 'pwd', cwd: 'project', timeoutMs: 5_000 },
        visibility: 'summary',
      },
    })
    assert.equal(emptyProjRes.status, 400)

    // 2. CODEX_API_KEY is stripped and >32 KiB multi-byte UTF-8 stdout is bounded & valid UTF-8.
    const truncRes = await srv.api('hooks/test', adminToken, {
      hook: {
        id: 'dry-run-trunc',
        name: 'Dry Run Truncate',
        enabled: true,
        scope: 'global',
        on: ['plan.completed'],
        priority: 100,
        action: {
          type: 'command',
          command: `node -e "process.stdout.write('CODEX=' + (process.env.CODEX_API_KEY || '') + '\\n'); process.stdout.write('中'.repeat(20000)); process.stdout.write('\\nEND_MARKER\\n')"`,
          cwd: 'hub_dir',
          timeoutMs: 5_000,
        },
        visibility: 'summary',
      },
    })
    assert.equal(truncRes.status, 200)
    assert.equal(truncRes.data.result.ok, true)
    const out = truncRes.data.result.stdout as string
    assert.ok(out.startsWith('CODEX=\n'))
    assert.ok(out.includes('... (output truncated) ...'))
    assert.ok(out.endsWith('\nEND_MARKER\n'))
    assert.equal(out.includes('\uFFFD'), false)
    assert.ok(Buffer.byteLength(out, 'utf8') <= 34 * 1024)

    // 3. Direct ShellHookRunner.run with dryRun: true creates NO .log file and returns logPath === ''.
    const directDry = await hookRunner.run({
      runId: 'dryrun_nolog_check',
      hookId: 'dry-run-trunc',
      event: 'plan.completed',
      command: 'echo dry-no-log',
      cwd: dir,
      timeoutMs: 5_000,
      dryRun: true,
      context: {
        hookId: 'dry-run-trunc',
        hookName: 'Dry Run Truncate',
        runId: 'dryrun_nolog_check',
        event: 'plan.completed',
        triggeredAt: 1_700_000_000_000,
        triggeredBy: 'alice',
        plan: {
          id: 0,
          slug: 'dry-run-sample',
          title: 'Dry',
          status: 'completed',
          initiator: 'alice',
        },
        project: null,
        tickets: [],
        targets: [],
        vars: {},
      },
    })
    assert.equal(directDry.status, 'succeeded')
    assert.equal(directDry.logPath, '')
    const hooksDir = join(dir, '.hooks')
    assert.equal(existsSync(join(hooksDir, 'dryrun_nolog_check.log')), false)
    assert.equal(existsSync(directDry.contextPath), true)
    // Clean up direct test context file.
    const { unlinkSync } = await import('node:fs')
    unlinkSync(directDry.contextPath)

    // 4. If hookRunner.run throws after writing contextPath, testHook still cleans it up in finally.
    let throwHooksDir = ''
    const throwingRunner: HookRunnerPort = {
      async run(req) {
        mkdirSync(throwHooksDir, { recursive: true })
        writeFsSync(join(throwHooksDir, `${req.runId}.context.json`), '{}')
        throw new Error('simulated runner crash')
      },
      readLog: async () => ({ ok: false, error: 'not found' }),
    }
    const throwHubSetup = makeHub({ hookRunner: throwingRunner, projects: [] })
    throwHooksDir = join(throwHubSetup.dir, '.hooks')
    try {
      const throwRes = await throwHubSetup.hub.testHook(
        {
          hook: {
            id: 'throw-check',
            name: 'Throw Check',
            enabled: true,
            scope: 'global',
            on: ['plan.completed'],
            priority: 100,
            action: { type: 'command', command: 'echo hi', cwd: 'hub_dir', timeoutMs: 5_000 },
            visibility: 'summary',
          },
        },
        { login: 'alice', admin: true },
      )
      assert.equal(throwRes.ok, false)
      if (!throwRes.ok) assert.equal(throwRes.status, 500)
      const remaining = existsSync(throwHooksDir) ? readdirSync(throwHooksDir) : []
      assert.deepEqual(remaining, [])
    } finally {
      await throwHubSetup.hub.close?.()
    }
  } finally {
    if (prevCodex === undefined) delete process.env.CODEX_API_KEY
    else process.env.CODEX_API_KEY = prevCodex
    await srv.close()
    await hub.close?.()
  }
})

test('listHookRuns projects view columns, uses composite *_created_id indexes without temp B-tree, and migrates legacy indexes', () => {
  const dir = tempDir('hooks-indexes-')
  const dbPath = join(dir, 'hub.db')

  // Seed legacy database state with old hook_run indexes, then reopen via openStore to verify migration.
  const seedDb = openStore(dbPath)
  try {
    seedDb.exec('DROP INDEX IF EXISTS hook_run_created_id')
    seedDb.exec('DROP INDEX IF EXISTS hook_run_plan_created_id')
    seedDb.exec('DROP INDEX IF EXISTS hook_run_hook_created_id')
    seedDb.exec('DROP INDEX IF EXISTS hook_run_project_created_id')
    seedDb.exec('DROP INDEX IF EXISTS hook_run_status_created_id')
    seedDb.exec('CREATE INDEX hook_run_plan ON hook_run (plan_id, created_at DESC)')
    seedDb.exec('CREATE INDEX hook_run_hook ON hook_run (hook_id, created_at DESC)')
    seedDb.exec('CREATE INDEX hook_run_created ON hook_run (created_at DESC)')
  } finally {
    seedDb.close()
  }

  // Verify readOnly openStore does not drop legacy indexes or create composite indexes.
  const roDb = openStore(dbPath, { readOnly: true })
  try {
    const roIndexNames = new Set(
      (
        roDb
          .prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'hook_run'")
          .all() as { name: string }[]
      ).map((r) => r.name),
    )
    for (const legacy of ['hook_run_plan', 'hook_run_hook', 'hook_run_created']) {
      assert.equal(
        roIndexNames.has(legacy),
        true,
        `readOnly openStore must not drop legacy index ${legacy}`,
      )
    }
    for (const composite of [
      'hook_run_created_id',
      'hook_run_plan_created_id',
      'hook_run_hook_created_id',
      'hook_run_project_created_id',
      'hook_run_status_created_id',
    ]) {
      assert.equal(
        roIndexNames.has(composite),
        false,
        `readOnly openStore must not create composite index ${composite}`,
      )
    }
    assert.deepStrictEqual(listHookRuns(roDb), [])
  } finally {
    roDb.close()
  }

  const db = openStore(dbPath)
  try {
    const indexNames = new Set(
      (
        db
          .prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'hook_run'")
          .all() as { name: string }[]
      ).map((r) => r.name),
    )
    for (const legacy of ['hook_run_plan', 'hook_run_hook', 'hook_run_created']) {
      assert.equal(indexNames.has(legacy), false, `expected legacy index ${legacy} to be dropped`)
    }
    for (const composite of [
      'hook_run_created_id',
      'hook_run_plan_created_id',
      'hook_run_hook_created_id',
      'hook_run_project_created_id',
      'hook_run_status_created_id',
    ]) {
      assert.equal(
        indexNames.has(composite),
        true,
        `expected composite index ${composite} to exist`,
      )
    }

    const plan1 = insertPlan(db, {
      sessionId: 'plan_sess_hook_idx_1',
      slug: 'plan-alpha',
      title: 'Plan Alpha',
      summary: 'Alpha',
      bodyMarkdown: '',
      status: PLAN_STATUS_CODE.completed,
      projectId: 'prj_alpha',
      projectName: 'alpha',
      authorRole: null,
      orchestratorRoleId: null,
      orchestratorRole: null,
      planningTicketId: null,
      initiator: 'alice',
      syncToProjectFile: false,
      createdAt: 1_700_000_000_001,
      updatedAt: 1_700_000_000_001,
    })
    const plan2 = insertPlan(db, {
      sessionId: 'plan_sess_hook_idx_2',
      slug: 'plan-beta',
      title: 'Plan Beta',
      summary: 'Beta',
      bodyMarkdown: '',
      status: PLAN_STATUS_CODE.completed,
      projectId: 'prj_beta',
      projectName: 'beta',
      authorRole: null,
      orchestratorRoleId: null,
      orchestratorRole: null,
      planningTicketId: null,
      initiator: 'bob',
      syncToProjectFile: false,
      createdAt: 1_700_000_000_002,
      updatedAt: 1_700_000_000_002,
    })

    const sampleContext = (runId: string, planId: number): HookContextPayload => ({
      hookId: 'hook-a',
      hookName: 'Hook A',
      runId,
      event: 'plan.completed',
      triggeredAt: 1_700_000_000_000,
      triggeredBy: 'alice',
      plan: {
        id: planId,
        slug: planId === plan1 ? 'plan-alpha' : 'plan-beta',
        title: 'Plan',
        status: 'completed',
        initiator: planId === plan1 ? 'alice' : 'bob',
      },
      project: { id: 'prj_alpha', name: 'alpha', kind: 'local', dir: '/tmp/alpha' },
      tickets: [],
      targets: [],
      vars: { env: 'test' },
    })

    // Seed rows including tied created_at timestamps to exercise the id DESC tie-breaker.
    const seededRuns: Array<{
      id: string
      hookId: string
      planId: number
      projectId: string
      status: 'succeeded' | 'failed' | 'timed_out'
      createdAt: number
      artifacts?: unknown[]
    }> = [
      {
        id: 'run_01',
        hookId: 'hook-a',
        planId: plan1,
        projectId: 'prj_alpha',
        status: 'succeeded',
        createdAt: 1_700_000_010_000,
        artifacts: [{ kind: 'report', path: '/tmp/a.txt' }],
      },
      {
        id: 'run_02',
        hookId: 'hook-a',
        planId: plan1,
        projectId: 'prj_alpha',
        status: 'failed',
        createdAt: 1_700_000_010_000,
      },
      {
        id: 'run_03',
        hookId: 'hook-b',
        planId: plan1,
        projectId: 'prj_alpha',
        status: 'timed_out',
        createdAt: 1_700_000_020_000,
      },
      {
        id: 'run_04',
        hookId: 'hook-b',
        planId: plan2,
        projectId: 'prj_beta',
        status: 'succeeded',
        createdAt: 1_700_000_020_000,
      },
      {
        id: 'run_05',
        hookId: 'hook-a',
        planId: plan2,
        projectId: 'prj_beta',
        status: 'failed',
        createdAt: 1_700_000_030_000,
      },
    ]

    for (const r of seededRuns) {
      insertHookRun(db, {
        id: r.id,
        hookId: r.hookId,
        hookName: `Name ${r.hookId}`,
        sourceScope: 'project',
        event: 'plan.completed',
        entityId: `plan-${r.planId}`,
        planId: r.planId,
        planSlug: r.planId === plan1 ? 'plan-alpha' : 'plan-beta',
        projectId: r.projectId,
        projectName: r.projectId === 'prj_alpha' ? 'alpha' : 'beta',
        command: 'echo ok',
        cwd: '/tmp/work',
        timeoutMs: 5_000,
        visibility: 'summary',
        status: r.status,
        summary: `summary-${r.id}`,
        error: r.status === 'failed' ? 'boom' : null,
        context: sampleContext(r.id, r.planId),
        artifacts: r.artifacts,
        triggeredBy: r.planId === plan1 ? 'alice' : 'bob',
        createdAt: r.createdAt,
        finishedAt: r.createdAt + 50,
      })
    }

    const captureListQuery = (filter?: Parameters<typeof listHookRuns>[1]) => {
      let capturedSql = ''
      let capturedParams: unknown[] = []
      const origPrepare = db.prepare.bind(db)
      const proxyDb = Object.create(db) as typeof db
      proxyDb.prepare = ((sql: string) => {
        capturedSql = sql
        const stmt = origPrepare(sql)
        const origAll = stmt.all.bind(stmt)
        stmt.all = ((...args: unknown[]) => {
          capturedParams = args
          return origAll(...(args as Parameters<typeof origAll>))
        }) as typeof stmt.all
        return stmt
      }) as typeof db.prepare

      const result = listHookRuns(proxyDb, filter)
      const planRows = db
        .prepare(`EXPLAIN QUERY PLAN ${capturedSql}`)
        .all(...(capturedParams as (string | number)[])) as { detail: string }[]
      return {
        result,
        sql: capturedSql,
        planDetails: planRows.map((p) => p.detail),
      }
    }

    const filterVariants: Array<{
      name: string
      filter?: Parameters<typeof listHookRuns>[1]
      expectedIds: string[]
      expectedIndex?: string
      expectSearch?: boolean
    }> = [
      {
        name: 'default',
        filter: undefined,
        expectedIds: ['run_05', 'run_04', 'run_03', 'run_02', 'run_01'],
        expectedIndex: 'hook_run_created_id',
        expectSearch: false,
      },
      {
        name: 'planId',
        filter: { planId: plan1 },
        expectedIds: ['run_03', 'run_02', 'run_01'],
        expectedIndex: 'hook_run_plan_created_id',
        expectSearch: true,
      },
      {
        name: 'hookId',
        filter: { hookId: 'hook-a' },
        expectedIds: ['run_05', 'run_02', 'run_01'],
        expectedIndex: 'hook_run_hook_created_id',
        expectSearch: true,
      },
      {
        name: 'projectId',
        filter: { projectId: 'prj_alpha' },
        expectedIds: ['run_03', 'run_02', 'run_01'],
        expectedIndex: 'hook_run_project_created_id',
        expectSearch: true,
      },
      {
        name: 'status',
        filter: { status: 'failed' },
        expectedIds: ['run_05', 'run_02'],
        expectedIndex: 'hook_run_status_created_id',
        expectSearch: true,
      },
      {
        name: 'initiator',
        filter: { initiator: 'alice' },
        expectedIds: ['run_03', 'run_02', 'run_01'],
      },
      {
        name: 'planId+status',
        filter: { planId: plan1, status: 'failed' },
        expectedIds: ['run_02'],
      },
      {
        name: 'projectId+status',
        filter: { projectId: 'prj_alpha', status: 'timed_out' },
        expectedIds: ['run_03'],
      },
    ]

    for (const variant of filterVariants) {
      const { result, sql, planDetails } = captureListQuery(variant.filter)
      const planText = planDetails.join(' | ')

      assert.equal(sql.includes('hr.*'), false, `${variant.name}: must not select hr.*`)
      assert.equal(
        sql.includes('context_json'),
        false,
        `${variant.name}: must not select context_json`,
      )
      assert.equal(
        planText.includes('TEMP B-TREE'),
        false,
        `${variant.name}: unexpected temp B-tree in query plan: ${planText}`,
      )
      if (variant.expectedIndex) {
        const expectedPrefix = variant.expectSearch
          ? `SEARCH hr USING INDEX ${variant.expectedIndex}`
          : `SCAN hr USING INDEX ${variant.expectedIndex}`
        assert.equal(
          planDetails.some((d) => d.includes(expectedPrefix)),
          true,
          `${variant.name}: expected "${expectedPrefix}" in query plan: ${planText}`,
        )
      }

      // Verify exact parity (row membership, ordering, and every field) with baseline getHookRunById + stripHookRunRecord.
      const expected = variant.expectedIds.map((id) => {
        const full = getHookRunById(db, id)
        assert.ok(full, `expected getHookRunById(${id}) to exist`)
        return stripHookRunRecord(full)
      })
      assert.deepStrictEqual(result, expected, `${variant.name}: output mismatch vs baseline`)
    }

    // Verify getHookRunById still reads and parses context_json intact.
    const fullRun = getHookRunById(db, 'run_01')
    assert.ok(fullRun?.context)
    assert.equal(fullRun.context.runId, 'run_01')
    assert.deepStrictEqual(fullRun.context.vars, { env: 'test' })

    // Corrupt context_json directly in SQLite and verify listHookRuns still succeeds without parsing it.
    db.prepare("UPDATE hook_run SET context_json = '{malformed-json' WHERE id = ?").run('run_05')
    const afterCorrupt = listHookRuns(db, { limit: 1 })
    assert.equal(afterCorrupt.length, 1)
    assert.equal(afterCorrupt[0].id, 'run_05')
    assert.equal('context' in afterCorrupt[0], false)
  } finally {
    db.close()
  }
})
