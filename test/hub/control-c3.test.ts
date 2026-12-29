// C3 conversational control-plane tests:
// - Non-admin 403 ADMIN_ONLY on all Hub config writes & terminal runCommand
// - L1 direct writes (projects upsert, new/non-breaking role upsert, auto-archive, reload_skills)
//   + receipt attachment + journal audit (`via: 'conversational_control'`)
// - Strict confirmation mode (upgrades L1 to proposal; downgrading strict -> tiered requires L2)
// - L2 proposals (project rename cascade counts, project delete, role prompt/model edit with full
//   before/after in diff_json, role delete, executor delete 409 ref check, main model switch, pause/resume)
// - Confirm & cancel via HTTP `/api/v1/proposals/*` and `sa_proposals(confirm/cancel)` + idempotency
// - Optimistic-locking `stale` conflict detection & 10-minute TTL `expired` transition
// - Terminal L2 `runCommand` proposal -> no dispatch before confirm -> scoped `ui.action` to originating clientSessionId
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { createServer } from 'node:http'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import test from 'node:test'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type { MainSession, MainSessionModel } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import type { ModelCatalog } from '../../src/adapters/sessions/shared/models.ts'
import { readConversationPage } from '../../src/hub/store/conversation.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import {
  CONTROL_PROMPT_TEXT,
  createControlTools,
} from '../../src/adapters/sessions/main/control-tools.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { Executor, ProfileInfo } from '../../src/protocol/assignment.ts'
import { githubSource } from '../../src/adapters/sources/github/index.ts'
import { defaultClientSources, FakeGitHub, issueComment } from '../support/fakes.ts'

function makeExecutor(profiles: ProfileInfo[], onReload?: () => void): Executor {
  let current = [...profiles]
  return {
    get profiles() {
      return current
    },
    updateProfiles(next) {
      current = [...next]
    },
    async reloadSkills() {
      onReload?.()
      return []
    },
    listSkills() {
      return []
    },
    async readSkillFile() {
      return null
    },
    attach() {},
    launch() {},
    cancel() {},
    busy() {
      return false
    },
    async idle() {},
    async close() {},
  }
}

function makeSession(): MainSession & { engine: SessionEngine; model: MainSessionModel } {
  let bound!: SessionEngine
  let currentModel: MainSessionModel = { provider: 'anthropic', modelId: 'claude-sonnet-4-5' }
  return {
    get engine() {
      return bound
    },
    get model() {
      return currentModel
    },
    bind(e) {
      bound = e
    },
    getModel() {
      return currentModel
    },
    async setModel(next) {
      currentModel = next
    },
    async route() {
      return []
    },
  }
}

function guiDirect(login: string, text: string, reqId: string, clientSessionId?: string): GuiEvent {
  return {
    source: 'gui',
    kind: 'instruct',
    requestId: reqId,
    login,
    text,
    ...(clientSessionId ? { clientSessionId } : {}),
  }
}

function makeCatalog(): ModelCatalog {
  return {
    defaultModel: { provider: 'anthropic', modelId: 'claude-sonnet-4-5' },
    providers: [
      {
        id: 'anthropic',
        name: 'Anthropic',
        local: false,
        models: [
          { id: 'claude-sonnet-4-5', name: 'Claude Sonnet 4.5', contextWindow: 200_000 },
          { id: 'claude-opus-4-6', name: 'Claude Opus 4.6', contextWindow: 200_000 },
        ],
      },
    ],
  }
}

function makeProfiles(): ProfileInfo[] {
  return [
    {
      id: 'claude-default',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      capabilities: ['tools:write'],
      model: 'claude-sonnet-4-5',
      satisfies: ['coder.high'],
    },
    {
      id: 'codex-unused',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      capabilities: ['tools:write'],
      satisfies: ['coder.high'],
    },
  ]
}

test('C3 RBAC: non-admin is blocked with 403 ADMIN_ONLY on all control writes and terminal runCommand', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-c3-rbac-'))
  const projDir = join(dir, 'repo-alpha')
  mkdirSync(projDir, { recursive: true })
  const dbPath = join(dir, 'hub.db')
  const session = makeSession()
  const exec = makeExecutor(makeProfiles())

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: session,
    executor: exec,
    modelCatalog: makeCatalog(),
    roles: [
      {
        name: 'coder',
        prompt: 'Write code.',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['claude-default'],
        collaboration: 'solo',
      },
    ],
    projects: [
      { id: 'prj_alpha', name: 'alpha', kind: 'local', path: projDir, ownerRole: 'coder' },
    ],
  })
  hub.users.add('alice', { admin: true })
  hub.users.add('bob', { admin: false })

  const db = new DatabaseSync(dbPath)
  hub.receive(guiDirect('bob', '帮我改配置', 'req-bob-1', 'win-bob'))
  const tid = (
    db
      .prepare(
        "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
      )
      .get() as {
      id: string
    }
  ).id

  const ctrl = session.engine.control!
  assert.equal(
    ctrl.projects(tid, { action: 'upsert', name: 'beta', kind: 'local', path: projDir }).code,
    'ADMIN_ONLY',
  )
  assert.equal(ctrl.projects(tid, { action: 'delete', name: 'alpha' }).code, 'ADMIN_ONLY')
  assert.equal(
    ctrl.roles(tid, { action: 'upsert', name: 'qa', prompt: 'Test.' }).code,
    'ADMIN_ONLY',
  )
  assert.equal(
    (await ctrl.executors(tid, { action: 'delete', id: 'codex-unused' })).code,
    'ADMIN_ONLY',
  )
  assert.equal(
    (await ctrl.settings(tid, { action: 'set_auto_archive', autoArchiveDays: 14 })).code,
    'ADMIN_ONLY',
  )
  assert.equal(
    (await ctrl.settings(tid, { action: 'pause', reason: 'maintenance' })).code,
    'ADMIN_ONLY',
  )
  assert.equal(
    (await ctrl.ui(tid, { action: 'open_terminal', project: '@alpha', runCommand: 'ls' })).code,
    'ADMIN_ONLY',
  )

  db.close()
  await hub.close()
  rmSync(dir, { recursive: true, force: true })
})

test('C3 L1 direct writes, receipt attachment, journal audit, and strict confirmation mode', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-c3-l1-'))
  const projA = join(dir, 'proj-a')
  const projB = join(dir, 'proj-b')
  mkdirSync(projA, { recursive: true })
  mkdirSync(projB, { recursive: true })
  const dbPath = join(dir, 'hub.db')
  const session = makeSession()
  let reloadCalls = 0
  const exec = makeExecutor(makeProfiles(), () => {
    reloadCalls++
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: exec,
    modelCatalog: makeCatalog(),
    roles: [
      {
        name: 'coder',
        prompt: 'Write code.',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['claude-default'],
        collaboration: 'solo',
      },
    ],
    projects: [{ id: 'prj_a', name: 'alpha', kind: 'local', path: projA, ownerRole: 'coder' }],
  })
  hub.users.add('alice', { admin: true })

  const db = new DatabaseSync(dbPath)
  const ctrl = session.engine.control!

  hub.receive(guiDirect('alice', '新增项目 beta 并把归档改成 14 天', 'req-l1-1', 'win-A'))
  const trig = db
    .prepare(
      "SELECT id, thread_id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
    )
    .get() as { id: string; thread_id: string }

  // L1 project upsert
  const projRes = ctrl.projects(trig.id, {
    action: 'upsert',
    name: '@beta',
    kind: 'local',
    path: projB,
    ownerRole: '@coder',
  })
  assert.equal(projRes.ok, true)
  assert.equal(projRes.status, 'applied')

  // L1 new role upsert
  const roleRes = ctrl.roles(trig.id, {
    action: 'upsert',
    name: '@qa',
    prompt: 'Write regression tests.',
    model: 'claude-sonnet-4-5',
  })
  assert.equal(roleRes.ok, true)
  assert.equal(roleRes.status, 'applied')

  // L1 auto-archive + reload skills
  const archRes = await ctrl.settings(trig.id, { action: 'set_auto_archive', autoArchiveDays: 14 })
  assert.equal(archRes.ok, true)
  assert.equal(hub.getAutoArchiveDays(), 14)

  const skillRes = await ctrl.settings(trig.id, { action: 'reload_skills' })
  assert.equal(skillRes.ok, true)
  assert.equal(reloadCalls, 1)

  // Router reply attaches receipts to conversation
  session.engine.reply(trig.thread_id, '已完成配置更新。')
  session.engine.route([{ triggerId: trig.id, decision: 'direct', note: 'control_direct' }])

  const page = readConversationPage(db, { limit: 20 })
  const routerMsg = page.items.find((i) => i.speaker === 'router' && i.triggerId === trig.id)
  assert.ok(routerMsg)
  assert.ok((routerMsg.actionReceipts?.length ?? 0) >= 4)
  assert.ok(routerMsg.actionReceipts!.some((r) => r.domain === 'projects' && r.target === 'beta'))

  // Journal recorded conversational_control audit trail
  const auditRows = db
    .prepare("SELECT data FROM journal WHERE kind = 'control.action_applied'")
    .all() as { data: string }[]
  assert.ok(auditRows.length >= 4)
  assert.ok(auditRows.every((r) => JSON.parse(r.data).via === 'conversational_control'))

  // Strict confirmation mode: upgrades L1 to proposal, and downgrading strict -> tiered requires L2!
  hub.receive(guiDirect('alice', '开启严格确认模式', 'req-strict-1', 'win-A'))
  const tid2 = (
    db
      .prepare(
        "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
      )
      .get() as {
      id: string
    }
  ).id
  const strictRes = await ctrl.settings(tid2, { action: 'set_confirm_mode', mode: 'strict' })
  assert.equal(strictRes.ok, true)
  assert.equal(strictRes.status, 'applied')
  assert.equal(hub.getControlConfirmMode(), 'strict')

  // Now L1 auto-archive becomes a pending proposal instead of writing directly!
  const strictArch = await ctrl.settings(tid2, { action: 'set_auto_archive', autoArchiveDays: 30 })
  assert.equal(strictArch.ok, true)
  assert.equal(strictArch.status, 'proposal_created')
  assert.equal(hub.getAutoArchiveDays(), 14) // unchanged until confirmed

  // Downgrading strict -> tiered also requires L2 confirmation!
  const downgradeRes = await ctrl.settings(tid2, { action: 'set_confirm_mode', mode: 'tiered' })
  assert.equal(downgradeRes.ok, true)
  assert.equal(downgradeRes.status, 'proposal_created')
  assert.equal(hub.getControlConfirmMode(), 'strict')

  db.close()
  await hub.close()
  rmSync(dir, { recursive: true, force: true })
})

test('C3 L2 proposals: lifecycle, HTTP confirm/cancel, idempotency, stale lock, TTL expiry, and terminal runCommand', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-c3-l2-'))
  const projA = join(dir, 'proj-a')
  mkdirSync(projA, { recursive: true })
  const dbPath = join(dir, 'hub.db')
  const session = makeSession()
  const exec = makeExecutor(makeProfiles())

  let clock = Date.now()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: exec,
    modelCatalog: makeCatalog(),
    now: () => clock,
    roles: [
      {
        name: 'coder',
        prompt: 'Line 1: Write clean code.\nLine 2: Keep tests green.',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['claude-default'],
        collaboration: 'solo',
      },
    ],
    projects: [{ id: 'prj_a', name: 'billing', kind: 'local', path: projA, ownerRole: 'coder' }],
  })
  const adminToken = hub.users.add('alice', { admin: true })
  const normalToken = hub.users.add('bob', { admin: false })

  // Start HTTP + WS server to test /api/v1/proposals*, /api/v1/settings*, and scoped ui.action
  const api = createClientApi(hub.apiDeps)
  const server = createServer((req, res) => api.clientApi(req, res))
  server.on('upgrade', (req, sock, head) => api.clientWs(req, sock, head))
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))
  const db = new DatabaseSync(dbPath)
  try {
    const port = (server.address() as { port: number }).port
    const postJson = async (path: string, body: unknown, token = adminToken) => {
      const resp = await fetch(`http://127.0.0.1:${port}/api/v1/${path}`, {
        method: 'POST',
        headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
        body: JSON.stringify(body),
      })
      return { status: resp.status, data: (await resp.json()) as Record<string, any> }
    }

    const ctrl = session.engine.control!

    // 1. Role prompt + model edit -> L2 proposal with snippet + full before/after preserved in diff_json
    hub.receive(guiDirect('alice', '把 @coder 模型换 opus 并加提示词', 'req-l2-role', 'win-A'))
    const trigRole = db
      .prepare(
        "SELECT id, thread_id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
      )
      .get() as { id: string; thread_id: string }

    const roleEdit = ctrl.roles(trigRole.id, {
      action: 'upsert',
      name: '@coder',
      model: 'anthropic/claude-opus-4-6',
      prompt: 'Line 1: Write clean code.\nLine 2: Keep tests green.\nLine 3: Read AGENTS.md first.',
    })
    assert.equal(roleEdit.ok, true)
    assert.equal(roleEdit.status, 'proposal_created')
    const rolePropId = String(roleEdit.proposalId)

    // Verify diff_json retains full before/after snapshots for future Right Dock Diff tab
    const propRow = db
      .prepare('SELECT diff_json FROM control_proposal WHERE id = ?')
      .get(rolePropId) as {
      diff_json: string
    }
    const parsedDiff = JSON.parse(propRow.diff_json)
    assert.equal(parsedDiff.before.model.modelId, 'claude-sonnet-4-5')
    assert.equal(parsedDiff.after.model.modelId, 'claude-opus-4-6')
    assert.ok(
      parsedDiff.items.some(
        (it: { field: string; snippet?: string }) =>
          it.field === 'prompt' && it.snippet?.includes('AGENTS.md'),
      ),
    )

    // Reply attaches proposalCard, hydrated as pending
    session.engine.reply(trigRole.thread_id, '已生成角色更新提案，请确认。')
    session.engine.route([{ triggerId: trigRole.id, decision: 'direct', note: 'control_direct' }])
    const convBefore = readConversationPage(db, { limit: 20 }).items.find(
      (i) => i.triggerId === trigRole.id && i.speaker === 'router',
    )
    assert.equal(convBefore?.proposalCard?.proposalId, rolePropId)
    assert.equal(convBefore?.proposalCard?.status, 'pending')

    // Non-admin cannot confirm via HTTP
    const bobConfirm = await postJson('proposals/confirm', { proposalId: rolePropId }, normalToken)
    assert.equal(bobConfirm.status, 403)

    // Admin confirms via HTTP -> applies + updates conversation hydration + idempotent on 2nd confirm
    const confirmRes = await postJson('proposals/confirm', { proposalId: rolePropId })
    assert.equal(confirmRes.status, 200)
    assert.equal(confirmRes.data.proposal.status, 'applied')

    const convAfter = readConversationPage(db, { limit: 20 }).items.find(
      (i) => i.triggerId === trigRole.id && i.speaker === 'router',
    )
    assert.equal(convAfter?.proposalCard?.status, 'applied')

    const secondConfirm = await postJson('proposals/confirm', { proposalId: rolePropId })
    assert.equal(secondConfirm.status, 409)

    // 2. Executor delete reference check returns 409 immediately
    hub.receive(guiDirect('alice', '删执行器', 'req-l2-exec', 'win-A'))
    const tidExec = (
      db
        .prepare(
          "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
        )
        .get() as {
        id: string
      }
    ).id
    const refBlocked = await ctrl.executors(tidExec, { action: 'delete', id: 'claude-default' })
    assert.equal(refBlocked.ok, false)
    assert.equal(refBlocked.status, 409)
    assert.equal(refBlocked.code, 'PROFILE_REFERENCED')

    // 3. Project rename L2 + optimistic lock stale protection
    const renameProp = ctrl.projects(tidExec, {
      action: 'rename',
      from: '@billing',
      to: 'billing-svc',
    })
    assert.equal(renameProp.ok, true)
    assert.equal(renameProp.status, 'proposal_created')
    const renamePropId = String(renameProp.proposalId)

    // Mutate projects out-of-band (simulating Settings UI edit)
    hub.setProjects('alice', [
      {
        id: 'prj_a',
        name: 'billing',
        kind: 'local',
        path: projA,
        ownerRole: 'coder',
        description: 'edited in UI',
      },
    ])

    const staleConfirm = await postJson('proposals/confirm', { proposalId: renamePropId })
    assert.equal(staleConfirm.status, 409)
    const staleRec = hub.listProposals({ status: 'stale' }).find((p) => p.id === renamePropId)
    assert.ok(staleRec)

    // 4. Main session model switch via sa_proposals(confirm) & pause via cancel
    const modelProp = await ctrl.settings(tidExec, {
      action: 'set_main_model',
      model: 'anthropic/claude-opus-4-6',
    })
    assert.equal(modelProp.status, 'proposal_created')
    assert.equal(hub.getMainSessionModel()?.modelId, 'claude-sonnet-4-5') // unchanged before confirm
    const confirmViaTool = await ctrl.proposals(tidExec, {
      action: 'confirm',
      proposalId: String(modelProp.proposalId),
    })
    assert.equal(confirmViaTool.ok, true)
    assert.equal(hub.getMainSessionModel()?.modelId, 'claude-opus-4-6')

    const pauseProp = await ctrl.settings(tidExec, { action: 'pause', reason: 'deploy' })
    assert.equal(pauseProp.status, 'proposal_created')
    const cancelRes = await postJson('proposals/cancel', {
      proposalId: String(pauseProp.proposalId),
    })
    assert.equal(cancelRes.status, 200)
    assert.equal(cancelRes.data.proposal.status, 'rejected')

    // 5. Terminal L2 runCommand proposal -> scoped ui.action ONLY after confirm to originating clientSessionId
    const receivedA: { kind: string; payload: Record<string, unknown> }[] = []
    const receivedB: { kind: string; payload: Record<string, unknown> }[] = []
    const openWs = (
      sessionId: string,
      sink: { kind: string; payload: Record<string, unknown> }[],
    ) =>
      new Promise<WebSocket>((resolve, reject) => {
        const ws = new WebSocket(
          `ws://127.0.0.1:${port}/api/v1/ws?token=${encodeURIComponent(adminToken)}&clientSessionId=${encodeURIComponent(sessionId)}`,
        )
        ws.addEventListener('open', () => resolve(ws))
        ws.addEventListener('error', (err) => reject(err))
        ws.addEventListener('message', (ev) => {
          try {
            const msg = JSON.parse(String(ev.data)) as {
              event?: string
              kind?: string
              payload?: Record<string, unknown>
            }
            if (msg.event === 'ui.action' && msg.kind) {
              sink.push({ kind: msg.kind, payload: msg.payload ?? {} })
            }
          } catch {}
        })
      })
    const wsA = await openWs('win-A', receivedA)
    const wsB = await openWs('win-B', receivedB)

    const termProp = await ctrl.ui(tidExec, {
      action: 'open_terminal',
      project: '@billing',
      runCommand: 'npm test',
    })
    assert.equal(termProp.ok, true)
    assert.equal(termProp.status, 'proposal_created')
    const termPropId = String(termProp.proposalId)
    // Must NOT dispatch any ui.action before confirmation.
    await new Promise((r) => setTimeout(r, 30))
    assert.equal(receivedA.length, 0)
    assert.equal(receivedB.length, 0)

    const termConfirm = await postJson('proposals/confirm', { proposalId: termPropId })
    assert.equal(termConfirm.status, 200)
    assert.equal(termConfirm.data.proposal.status, 'applied')
    assert.equal(termConfirm.data.result.runCommand, 'npm test')
    assert.equal(termConfirm.data.result.delivered, 1)
    await new Promise((r) => setTimeout(r, 30))
    assert.equal(receivedA.length, 1)
    assert.equal(receivedA[0].kind, 'open_terminal')
    assert.equal(receivedA[0].payload.runCommand, 'npm test')
    assert.equal(receivedA[0].payload.proposalId, termPropId)
    assert.equal(receivedB.length, 0)

    wsA.close()
    wsB.close()

    // 6. TTL expiry (advance clock > 10 minutes)
    const delProp = ctrl.projects(tidExec, { action: 'delete', name: '@billing' })
    assert.equal(delProp.status, 'proposal_created')
    const delPropId = String(delProp.proposalId)
    clock += 11 * 60_000
    const expiredConfirm = await postJson('proposals/confirm', { proposalId: delPropId })
    assert.equal(expiredConfirm.status, 409)
    assert.ok(hub.listProposals({ status: 'expired' }).some((p) => p.id === delPropId))

    // 7. HTTP settings/save supports controlConfirmMode independently
    const modeSave = await postJson('settings/save', { controlConfirmMode: 'strict' })
    assert.equal(modeSave.status, 200)
    assert.equal(modeSave.data.controlConfirmMode, 'strict')
    const settingsGet = await postJson('settings', {})
    assert.equal(settingsGet.status, 200)
    assert.equal(settingsGet.data.controlConfirmMode, 'strict')

    // 8. Downgrading strict -> tiered warning does not leak internal tier jargon (L1/L2)
    const downgrade = await ctrl.settings(tidExec, { action: 'set_confirm_mode', mode: 'tiered' })
    assert.equal(downgrade.ok, true)
    assert.equal(downgrade.status, 'proposal_created')
    const downgradeWarnings = (downgrade.diff as { warnings?: string[] })?.warnings ?? []
    assert.ok(downgradeWarnings.length > 0)
    for (const w of downgradeWarnings) {
      assert.doesNotMatch(w, /\bL[012]\b/i)
    }
  } finally {
    server.closeAllConnections()
    await new Promise<void>((resolve) => server.close(() => resolve()))
    db.close()
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('C3 control prompt & tool descriptions do not leak internal tier jargon', () => {
  assert.match(CONTROL_PROMPT_TEXT, /NEVER expose internal risk-tier codes/)
  assert.doesNotMatch(CONTROL_PROMPT_TEXT, /\bL[12]\s+changes\b/)
  const tools = createControlTools({} as SessionEngine)
  for (const tool of tools) {
    assert.doesNotMatch(
      tool.description,
      /\bL[012]\b/,
      `tool ${tool.name} description should not expose L0/L1/L2`,
    )
  }
})

test('Role control-plane handoff: forced-L2 proposal for handbackFrom (even on L1 writes), GitHub handback blocked 403, and E2E role workflow refinement -> handback -> Router proposal -> admin confirm', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-control-handoff-'))
  const projDir = join(dir, 'repo-demo')
  mkdirSync(projDir, { recursive: true })
  const dbPath = join(dir, 'hub.db')

  let now = 2_000_000_000_000
  const profiles: ProfileInfo[] = [
    {
      id: 'w-claude',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const catalog = makeCatalog()
  const executor = makeExecutor(profiles)

  const FINALIZED_PROMPT =
    'You are coder v2.\n1. Always read tests first.\n2. Run typecheck before reporting.'
  let refinedTicketId = ''
  let l1ProjectProposalId = ''
  let rolePromptProposalId = ''
  let githubHandbackStatus = 0
  let githubHandbackCode = ''
  let roleReadPromptBefore = ''
  let routeErr: unknown

  let routerEngine!: SessionEngine
  const session: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      try {
        for (const c of candidates) {
          const ctx = routerEngine.evalContext(c.triggerId)
          assert.ok(!('error' in ctx))
          if ('error' in ctx) continue

          // GitHub handback must be rejected with 403 FORBIDDEN_SOURCE by control guard.
          if (ctx.handbackFrom && (ctx.handbackReason ?? '').includes('GitHub')) {
            const denied = routerEngine.control!.roles(c.triggerId, {
              action: 'upsert',
              name: 'coder',
              prompt: 'Hacked from GitHub',
            })
            githubHandbackStatus = Number(denied.status ?? 0)
            githubHandbackCode = String(denied.code ?? '')
            routerEngine.route([
              { triggerId: c.triggerId, decision: 'ignore', note: 'github_denied' },
            ])
            continue
          }

          // GUI direct handback: verify formerly-L1 project upsert is FORCED into L2 proposal,
          // and role prompt upsert reads deliverable from handbackReportId and creates L2 proposal with sourceTicketId.
          if (ctx.handbackFrom) {
            assert.equal(ctx.handbackFrom, refinedTicketId)
            assert.match(ctx.handbackReason ?? '', /coder/)
            assert.ok(ctx.handbackReportId && ctx.handbackReportId > 0)

            const rep = routerEngine.reportContext(ctx.handbackReportId!)
            assert.ok(!('error' in rep))
            const finalizedBody = !('error' in rep) ? (rep.deliverable?.body ?? '') : ''
            assert.equal(finalizedBody, FINALIZED_PROMPT)

            // Even a normally-L1 write (new project upsert under tiered confirmMode) MUST be forced into L2 proposal.
            const forcedL1 = routerEngine.control!.projects(c.triggerId, {
              action: 'upsert',
              name: 'handoff-proj',
              kind: 'local',
              path: projDir,
            })
            assert.equal(forcedL1.ok, true)
            assert.equal(
              forcedL1.status,
              'proposal_created',
              'handed-back L1 write must never auto-apply',
            )
            assert.equal(forcedL1.riskLevel, 'L2')
            assert.equal(forcedL1.sourceTicketId, refinedTicketId)
            l1ProjectProposalId = String(forcedL1.proposalId)

            // Update @coder prompt using the finalized deliverable from the ticket.
            const roleProp = routerEngine.control!.roles(c.triggerId, {
              action: 'upsert',
              name: 'coder',
              prompt: finalizedBody,
            })
            assert.equal(roleProp.ok, true)
            assert.equal(roleProp.status, 'proposal_created')
            assert.equal(roleProp.riskLevel, 'L2')
            assert.equal(roleProp.sourceTicketId, refinedTicketId)
            rolePromptProposalId = String(roleProp.proposalId)

            routerEngine.reply(ctx.threadId, '已根据工单定稿生成角色更新确认卡片，请确认后生效。')
            routerEngine.route([
              { triggerId: c.triggerId, decision: 'direct', note: 'control_direct' },
            ])
            continue
          }

          routerEngine.route([{ triggerId: c.triggerId, decision: 'accept', role: 'coder' }])
        }
      } catch (err) {
        routeErr = err
        throw err
      }
      return []
    },
    async relay() {},
  }

  let roleEngineBound!: RoleEngine
  const roleSessions: RoleSessions = {
    bind(e) {
      roleEngineBound = e
    },
    async send(card: RoleCard) {
      if (card.kind !== 'dispatch') return
      const tCtx = roleEngineBound.ticketContext(card.ticketId)
      if (!('error' in tCtx) && tCtx.source === 'github') {
        roleEngineBound.handback(card.ticketId, card.role, {
          reason: 'Try updating role from GitHub issue',
          endTicket: true,
        })
        return
      }
      refinedTicketId = card.ticketId
      const existingRole = roleEngineBound.readRoles?.({ name: '@coder' })
      if (existingRole && 'role' in existingRole) {
        roleReadPromptBefore = existingRole.role.prompt
      }
      const hb = roleEngineBound.handback(card.ticketId, card.role, {
        reason: 'Finalize @coder workflow prompt and hand off to Router for confirmation',
        deliverable: { title: 'coder workflow v2', body: FINALIZED_PROMPT },
        endTicket: true,
      })
      assert.equal(hb.ok, true)
    },
  }

  const github = new FakeGitHub()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [githubSource({ botLogin: 'superagent', repos: ['acme/*'], client: github })],
    mainSession: session,
    roleSessions,
    executor,
    modelCatalog: catalog,
    roles: [
      {
        name: 'coder',
        prompt: 'You are coder v1.',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['w-claude'],
        collaboration: 'solo',
      },
    ],
    projects: [],
    now: () => (now += 1000),
  })
  hub.users.add('alice', { admin: true })

  try {
    // 1. GUI direct human ticket refines @coder workflow -> hands back to Router -> L2 proposals created
    hub.receive(
      guiDirect('alice', '帮我打磨一下 @coder 的工作流并更新', 'handoff-wf-1', 'gui-sess-1'),
    )
    await hub.drain()

    assert.equal(routeErr, undefined)
    assert.ok(refinedTicketId)
    assert.equal(roleReadPromptBefore, 'You are coder v1.')
    const pendingTicket = hub.ticket(refinedTicketId)
    assert.equal(
      pendingTicket?.phase,
      'person/review',
      'origin ticket must await approval while proposals are pending',
    )
    assert.equal(pendingTicket?.statusReason, 'pending_approval')
    assert.ok(l1ProjectProposalId)
    assert.ok(rolePromptProposalId)

    // Verify neither project nor role changed before admin confirmation.
    const projBefore = roleEngineBound.readProjects?.()
    assert.ok(projBefore && 'projects' in projBefore)
    assert.equal(
      projBefore.projects.length,
      0,
      'forced-L2 project upsert must not apply before confirmation',
    )
    const roleBefore = roleEngineBound.readRoles?.({ name: 'coder' })
    assert.ok(roleBefore && 'role' in roleBefore)
    assert.equal(roleBefore.role.prompt, 'You are coder v1.')

    // Verify conversation item carries proposalCard with sourceTicketId provenance.
    const db = new DatabaseSync(dbPath)
    try {
      const page = readConversationPage(db, { to: 'main' })
      const routerItem = page.items.find((i) => i.speaker === 'router' && i.proposalCards?.length)
      assert.ok(routerItem, 'main conversation must include router reply with proposal cards')
      const roleCard = routerItem!.proposalCards!.find((p) => p.proposalId === rolePromptProposalId)
      assert.ok(roleCard)
      assert.equal(roleCard!.sourceTicketId, refinedTicketId)
      assert.equal(roleCard!.riskLevel, 'L2')
    } finally {
      db.close()
    }

    // Admin confirms first proposal -> roles updated live, but ticket stays pending_approval while second proposal is still pending.
    const confirmed = await routerEngine.control!.confirmProposal(
      rolePromptProposalId,
      { login: 'alice', admin: true },
      'gui',
    )
    assert.equal(confirmed.ok, true)
    const roleAfter = roleEngineBound.readRoles?.({ name: 'coder' })
    assert.ok(roleAfter && 'role' in roleAfter)
    assert.equal(roleAfter.role.prompt, FINALIZED_PROMPT)
    assert.equal(hub.ticket(refinedTicketId)?.phase, 'person/review')
    assert.equal(hub.ticket(refinedTicketId)?.statusReason, 'pending_approval')

    // Admin confirms final pending proposal -> origin ticket auto-ends with reason proposal_applied.
    const confirmedSecond = await routerEngine.control!.confirmProposal(
      l1ProjectProposalId,
      { login: 'alice', admin: true },
      'gui',
    )
    assert.equal(confirmedSecond.ok, true)
    const settledTicket = hub.ticket(refinedTicketId)
    assert.equal(settledTicket?.phase, 'ended')
    assert.equal(settledTicket?.ended?.reason, 'proposal_applied')

    // 2. GitHub-triggered ticket calling handback must still be blocked with 403 FORBIDDEN_SOURCE.
    hub.receive(issueComment({ commentId: 8801, body: '@superagent github-handoff update coder' }))
    await hub.drain()
    assert.equal(githubHandbackStatus, 403)
    assert.equal(githubHandbackCode, 'FORBIDDEN_SOURCE')
  } finally {
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})

test('control-plane handback origin ticket stays in person/review (never idle or ended) when proposal is cancelled or expired', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-control-handoff-cancel-'))
  const dbPath = join(dir, 'hub.db')
  const profiles: ProfileInfo[] = [
    {
      id: 'w-claude',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]
  const catalog = makeCatalog()
  const executor = makeExecutor(profiles)
  let now = 1_730_000_000_000
  let routerEngine!: SessionEngine
  let roleEngineBound!: RoleEngine
  const createdProposals: { ticketId: string; proposalId: string }[] = []

  const session: MainSession = {
    bind(engine) {
      routerEngine = engine
    },
    async route(candidates) {
      for (const cand of candidates) {
        const ctx = routerEngine.evalContext(cand.triggerId)
        assert.ok(!('error' in ctx))
        if (!('error' in ctx) && ctx.handbackFrom) {
          assert.ok(
            ctx.handbackDeliverable?.body,
            'handbackDeliverable must be surfaced directly in evalContext',
          )
          const roleRes = routerEngine.control!.roles(cand.triggerId, {
            action: 'upsert',
            name: 'coder',
            prompt: ctx.handbackDeliverable!.body,
          }) as { ok: boolean; status?: string; proposalId?: string }
          assert.equal(roleRes.ok, true)
          assert.equal(roleRes.status, 'proposal_created')
          createdProposals.push({ ticketId: ctx.handbackFrom, proposalId: roleRes.proposalId! })
          routerEngine.reply(cand.threadId, '已生成变更确认卡片，请审批。')
          routerEngine.route([
            { triggerId: cand.triggerId, decision: 'direct', note: 'control_direct' },
          ])
          continue
        }
        routerEngine.route([{ triggerId: cand.triggerId, decision: 'accept', role: 'coder' }])
      }
      return []
    },
    async relay() {},
  }

  const roleSessions: RoleSessions = {
    bind(engine) {
      roleEngineBound = engine
    },
    async close() {},
    async send(card) {
      if (card.kind !== 'dispatch') return
      const hb = roleEngineBound.handback(card.ticketId, card.role, {
        reason: 'Hand off updated coder prompt',
        deliverable: { title: 'coder prompt', body: `Updated prompt for ${card.ticketId}` },
      })
      assert.equal(hb.ok, true)
    },
  }

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    roleSessions,
    executor,
    modelCatalog: catalog,
    roles: [
      {
        name: 'coder',
        prompt: 'You are coder v1.',
        model: {
          provider: { name: 'anthropic', kind: 'approved_saas' },
          modelId: 'claude-sonnet-4-5',
        },
        workers: ['w-claude'],
        collaboration: 'solo',
      },
    ],
    projects: [],
    now: () => (now += 1000),
  })
  hub.users.add('alice', { admin: true })

  try {
    // Case A: Cancelled proposal -> stays in person/review (not ended, not idle), clears pending_approval, shows cancellation detail.
    hub.receive(guiDirect('alice', '调整 @coder 提示词（取消测试）', 'hb-cancel-1', 'gui-sess-c'))
    await hub.drain()
    const first = createdProposals[0]!
    assert.equal(hub.ticket(first.ticketId)?.phase, 'person/review')
    assert.equal(hub.ticket(first.ticketId)?.statusReason, 'pending_approval')

    const cancelled = routerEngine.control!.cancelProposal(
      first.proposalId,
      { login: 'alice', admin: true },
      'gui',
    )
    assert.equal(cancelled.ok, true)
    const afterCancel = hub.ticket(first.ticketId)
    assert.equal(
      afterCancel?.phase,
      'person/review',
      'cancelled proposal must keep origin ticket in person/review',
    )
    assert.equal(afterCancel?.statusReason, undefined)
    assert.match(afterCancel?.statusDetail ?? '', /已取消/)

    // Case B: Expired proposal -> stays in person/review (not ended, not idle), clears pending_approval, shows expiry detail.
    hub.receive(guiDirect('alice', '调整 @coder 提示词（过期测试）', 'hb-expire-1', 'gui-sess-e'))
    await hub.drain()
    const second = createdProposals[1]!
    assert.equal(hub.ticket(second.ticketId)?.phase, 'person/review')
    assert.equal(hub.ticket(second.ticketId)?.statusReason, 'pending_approval')

    now += 11 * 60_000
    routerEngine.control!.listProposals({ status: 'pending' })
    const afterExpire = hub.ticket(second.ticketId)
    assert.equal(
      afterExpire?.phase,
      'person/review',
      'expired proposal must keep origin ticket in person/review',
    )
    assert.equal(afterExpire?.statusReason, undefined)
    assert.match(afterExpire?.statusDetail ?? '', /已过期/)
  } finally {
    await hub.close()
    rmSync(dir, { recursive: true, force: true })
  }
})
