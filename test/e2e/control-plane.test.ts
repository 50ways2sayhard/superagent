import { defaultClientSources } from '../support/fakes.ts'
// C4 conversational control-plane & E2E tests:
// - sa_cron: RBAC (non-admin 403), L1 upsert (create + toggle enabled), L2 run_now & delete
// - sa_tickets(control/feedback): non-admin owner control (close/archive/unarchive/reopen/start/set_deps L1,
//   stop L2 confirmed by owner!) + 403 on another user's ticket + feedback labeling
// - sa_plans: create/update/export/accept/archive/unarchive (L1) + cancel/delete (L2) + ownership RBAC
// - sa_status(resolve_health): non-admin 403 + dead effect/outbox retry & dismiss via L2 proposal
// - Mixed-intent E2E: single turn runs L1 sa_projects(upsert) AND route(accept) creating a work Ticket
// - CLI degradation E2E: CLI ask trigger calling sa_ui(open_file/update_prefs) returns cliFallback without error
import assert from 'node:assert/strict'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import test from 'node:test'
import { openHub } from '../../src/hub/hub.ts'
import type { Candidate, MainSession, Route } from '../../src/hub/session/main-session.ts'
import type { RouteDecision, SessionEngine } from '../../src/hub/session/types.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { CliEvent } from '../../src/adapters/sources/cli.ts'
import type { Executor, ProfileInfo } from '../../src/protocol/assignment.ts'

const PROFILES: ProfileInfo[] = [
  {
    id: 'claude-default',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    capabilities: ['tools:write'],
    model: 'claude-sonnet-4-5',
    satisfies: ['coder.high'],
  },
]

function makeExecutor(): Executor {
  let profiles = [...PROFILES]
  return {
    get profiles() {
      return profiles
    },
    updateProfiles(next) {
      profiles = [...next]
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

class ScriptedMainSession implements MainSession {
  engine!: SessionEngine
  onRoute?: (
    c: Candidate,
    engine: SessionEngine,
  ) => Promise<RouteDecision[] | void> | RouteDecision[] | void
  bind(e: SessionEngine) {
    this.engine = e
  }
  async route(candidates: Candidate[]): Promise<Route[]> {
    for (const c of candidates) {
      const decisions = (await this.onRoute?.(c, this.engine)) ?? []
      if (decisions.length) this.engine.route(decisions)
    }
    return candidates.flatMap((c) => {
      const d = this.engine.decisionFor(c.triggerId)
      return d
        ? [
            {
              triggerId: c.triggerId,
              decision: d.decision,
              ...(d.note ? { note: d.note } : {}),
            } as Route,
          ]
        : []
    })
  }
}

function guiDirect(
  login: string,
  text: string,
  reqId: string,
  clientSessionId = 'win-A',
): GuiEvent {
  return { source: 'gui', kind: 'instruct', requestId: reqId, login, text, clientSessionId }
}

function cliAsk(login: string, text: string, reqId: string): CliEvent {
  return { source: 'cli', kind: 'ask', requestId: reqId, login, text }
}

test('C4 sa_cron & sa_status(resolve_health): RBAC, L1 upsert, L2 run_now/delete, and Health Board L2 resolve', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-c4-cron-'))
  const projDir = join(dir, 'repo')
  mkdirSync(projDir, { recursive: true })
  const dbPath = join(dir, 'hub.db')
  const session = new ScriptedMainSession()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: session,
    executor: makeExecutor(),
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
    projects: [{ id: 'prj_demo', name: 'demo', kind: 'local', path: projDir, ownerRole: 'coder' }],
  })
  hub.users.add('alice', { admin: true })
  hub.users.add('bob', { admin: false })

  const db = new DatabaseSync(dbPath)
  const ctrl = session.engine.control!

  // Seed dead effect and dead outbox items for Health Board tests.
  const deadEffectId = Number(
    db
      .prepare(
        "INSERT INTO effect (kind, payload, attempts, next_at, done, last_error) VALUES ('eval', '{}', 5, 0, -1, 'boom')",
      )
      .run().lastInsertRowid,
  )
  const deadOutboxId = Number(
    db
      .prepare(
        'INSERT INTO outbox (ticket_id, address, body, attempts, next_at, sent, last_error) VALUES (NULL, \'{"source":"gui","thread":"gui:1"}\', \'hi\', 5, 0, -1, \'net err\')',
      )
      .run().lastInsertRowid,
  )

  // Non-admin blocked on cron writes & resolve_health
  hub.receive(guiDirect('bob', '新建定时任务', 'req-bob-cron'))
  // Received_at only has millisecond resolution: bob's and alice's triggers below land in the same
  // millisecond often enough that "latest queued trigger" resolves to the wrong actor. Address them by
  // the deterministic id built from their request ids instead.
  const bobTid = 'gui:instruct:req-bob-cron'
  assert.equal(
    ctrl.cron(bobTid, { action: 'upsert', job: 'nightly', everyMs: 60_000, prompt: 'check' }).code,
    'ADMIN_ONLY',
  )
  assert.equal(
    (
      await ctrl.status(bobTid, {
        action: 'resolve_health',
        healthKind: 'effect',
        itemId: deadEffectId,
        resolution: 'retry',
      })
    ).code,
    'ADMIN_ONLY',
  )

  // Admin L1 cron upsert (create + toggle disabled)
  hub.receive(guiDirect('alice', '维护定时任务和健康项', 'req-alice-cron'))
  const aliceTid = 'gui:instruct:req-alice-cron'
  const createdCron = ctrl.cron(aliceTid, {
    action: 'upsert',
    job: 'nightly-audit',
    everyMs: 3_600_000,
    role: '@coder',
    project: '@demo',
    prompt: 'Review open PRs',
  })
  assert.equal(createdCron.ok, true)
  assert.equal(createdCron.status, 'applied')
  assert.equal(hub.cronJobs().length, 1)
  assert.equal(hub.cronJobs()[0].enabled, true)

  const toggledCron = ctrl.cron(aliceTid, {
    action: 'upsert',
    job: 'nightly-audit',
    enabled: false,
  })
  assert.equal(toggledCron.ok, true)
  assert.equal(hub.cronJobs()[0].enabled, false)

  // Admin L2 cron run_now -> proposal -> confirm triggers manual cron
  const runNowProp = ctrl.cron(aliceTid, { action: 'run_now', job: 'nightly-audit' })
  assert.equal(runNowProp.status, 'proposal_created')
  const runNowConfirm = await hub.confirmProposal(String(runNowProp.proposalId), {
    login: 'alice',
    admin: true,
  })
  assert.equal(runNowConfirm.ok, true)
  assert.ok(String(runNowConfirm.result?.triggerId).startsWith('cron:nightly-audit:manual:'))

  // Admin L2 cron delete -> proposal -> confirm removes job
  const delCronProp = ctrl.cron(aliceTid, { action: 'delete', job: 'nightly-audit' })
  assert.equal(delCronProp.status, 'proposal_created')
  assert.equal(hub.cronJobs().length, 1)
  const delCronConfirm = await hub.confirmProposal(String(delCronProp.proposalId), {
    login: 'alice',
    admin: true,
  })
  assert.equal(delCronConfirm.ok, true)
  assert.equal(hub.cronJobs().length, 0)

  // Admin L2 resolve_health: retry effect & dismiss outbox
  const retryProp = await ctrl.status(aliceTid, {
    action: 'resolve_health',
    healthKind: 'effect',
    itemId: deadEffectId,
    resolution: 'retry',
  })
  assert.equal(retryProp.status, 'proposal_created')
  const retryConfirm = await hub.confirmProposal(String(retryProp.proposalId), {
    login: 'alice',
    admin: true,
  })
  assert.equal(retryConfirm.ok, true)
  // Retry requeues the dead effect (done 0, next_at now) and the hub re-delivers it right away, so
  // `done` is not settled when confirm returns: this seeded effect carries an empty payload, fails the
  // re-delivery and is marked dead again. The journal record is the timing-independent evidence that
  // the retry was applied.
  assert.ok(
    db
      .prepare("SELECT 1 FROM journal WHERE kind = 'health.retried' AND json_extract(ref, '$') = ?")
      .get(deadEffectId),
    'confirming the retry should journal health.retried for the dead effect',
  )

  const dismissProp = await ctrl.status(aliceTid, {
    action: 'resolve_health',
    healthKind: 'outbox',
    itemId: deadOutboxId,
    resolution: 'dismiss',
  })
  assert.equal(dismissProp.status, 'proposal_created')
  const dismissConfirm = await hub.confirmProposal(String(dismissProp.proposalId), {
    login: 'alice',
    admin: true,
  })
  assert.equal(dismissConfirm.ok, true)
  assert.equal(
    (db.prepare('SELECT sent FROM outbox WHERE id = ?').get(deadOutboxId) as { sent: number }).sent,
    1,
  )

  db.close()
  await hub.close()
  rmSync(dir, { recursive: true, force: true })
})

test('C4 sa_tickets(control/feedback) & sa_plans(create/update/transition/export) with owner RBAC', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-c4-tp-'))
  const projDir = join(dir, 'repo')
  mkdirSync(projDir, { recursive: true })
  const dbPath = join(dir, 'hub.db')
  const session = new ScriptedMainSession()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice', 'bob'],
    sources: [],
    mainSession: session,
    executor: makeExecutor(),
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
    projects: [{ id: 'prj_demo', name: 'demo', kind: 'local', path: projDir, ownerRole: 'coder' }],
  })
  hub.users.add('alice', { admin: true })
  hub.users.add('bob', { admin: false })

  const db = new DatabaseSync(dbPath)
  const ctrl = session.engine.control!

  // Create one ticket owned by bob and one owned by alice
  session.onRoute = (cand) => [
    { triggerId: cand.triggerId, decision: 'accept', project: 'demo', role: 'coder' },
  ]
  hub.receive(guiDirect('bob', 'Bob 的任务', 'req-bob-work'))
  await hub.drain({ untilRunning: true })
  const bobTicketId = (
    db
      .prepare("SELECT id FROM ticket WHERE json_extract(placement, '$.initiator') = 'bob' LIMIT 1")
      .get() as { id: string }
  ).id

  hub.receive(guiDirect('alice', 'Alice 的任务', 'req-alice-work'))
  await hub.drain({ untilRunning: true })
  const aliceTicketId = (
    db
      .prepare(
        "SELECT id FROM ticket WHERE json_extract(placement, '$.initiator') = 'alice' LIMIT 1",
      )
      .get() as { id: string }
  ).id

  // Bob can stop (L2 confirmed by owner!), close, archive, unarchive, reopen, and submit feedback on OWN ticket
  session.onRoute = undefined
  hub.receive(guiDirect('bob', '管理我自己的任务与计划', 'req-bob-ctrl'))
  const bobTid = (
    db
      .prepare(
        "SELECT id FROM trigger WHERE disposition = 'queued' ORDER BY received_at DESC LIMIT 1",
      )
      .get() as { id: string }
  ).id

  // Bob gets 403 on Alice's ticket
  assert.equal(
    (await ctrl.tickets(bobTid, { action: 'control', ticketId: aliceTicketId, op: 'close' })).code,
    'FORBIDDEN',
  )

  // Bob's stop on own ticket -> L2 proposal -> Bob (non-admin owner!) CAN confirm it
  const stopProp = await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'stop',
    reason: 'pause',
  })
  assert.equal(stopProp.status, 'proposal_created')
  const bobConfirmStop = await hub.confirmProposal(String(stopProp.proposalId), {
    login: 'bob',
    admin: false,
  })
  assert.equal(bobConfirmStop.ok, true)
  if (bobConfirmStop.ok) {
    assert.equal(bobConfirmStop.receipt?.action, 'stop')
    assert.equal(bobConfirmStop.receipt?.proposalId, String(stopProp.proposalId))
    assert.equal(bobConfirmStop.receipt?.summary, `已停止工单 ${bobTicketId}`)
  }

  // Close -> duplicate close 409 -> unarchive 409 -> archive -> unarchive -> reopen -> duplicate reopen 409 (all L1)
  const closeRes = (await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'close',
  })) as { ok: boolean; receipt?: Record<string, unknown> }
  assert.equal(closeRes.ok, true)
  assert.equal(closeRes.receipt?.summary, `已关闭工单 ${bobTicketId}`)
  assert.equal('proposalId' in (closeRes.receipt ?? {}), false)

  const closeAgain = await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'close',
  })
  assert.equal(closeAgain.ok, false)
  assert.equal(closeAgain.status, 409)
  assert.equal(closeAgain.code, 'CONFLICT')
  assert.equal(closeAgain.error, 'ticket has already ended')

  const unarchiveBeforeArchive = await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'unarchive',
  })
  assert.equal(unarchiveBeforeArchive.ok, false)
  assert.equal(unarchiveBeforeArchive.status, 409)
  assert.equal(unarchiveBeforeArchive.code, 'CONFLICT')
  assert.equal(unarchiveBeforeArchive.error, 'ticket is not archived')

  const archiveRes = (await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'archive',
  })) as { ok: boolean; receipt?: Record<string, unknown> }
  assert.equal(archiveRes.ok, true)
  assert.equal(archiveRes.receipt?.summary, `已归档工单 ${bobTicketId}`)
  assert.equal('proposalId' in (archiveRes.receipt ?? {}), false)

  const unarchiveRes = (await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'unarchive',
  })) as { ok: boolean; receipt?: Record<string, unknown> }
  assert.equal(unarchiveRes.ok, true)
  assert.equal(unarchiveRes.receipt?.summary, `已取消归档工单 ${bobTicketId}`)
  assert.equal('proposalId' in (unarchiveRes.receipt ?? {}), false)

  const reopenRes = (await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'reopen',
  })) as { ok: boolean; receipt?: Record<string, unknown> }
  assert.equal(reopenRes.ok, true)
  assert.equal(reopenRes.receipt?.summary, `已重开工单 ${bobTicketId}`)
  assert.equal('proposalId' in (reopenRes.receipt ?? {}), false)

  const reopenAgain = await ctrl.tickets(bobTid, {
    action: 'control',
    ticketId: bobTicketId,
    op: 'reopen',
  })
  assert.equal(reopenAgain.ok, false)
  assert.equal(reopenAgain.status, 409)
  assert.equal(reopenAgain.code, 'CONFLICT')
  assert.equal(reopenAgain.error, 'ticket is already open')

  // Feedback on own ticket
  const fbRes = await ctrl.tickets(bobTid, {
    action: 'feedback',
    ticketId: bobTicketId,
    label: 'correct',
    note: 'good route',
  })
  assert.equal(fbRes.ok, true)

  // Plans: Bob creates, updates, exports, archives, unarchives, then cancels & deletes via L2 proposal
  const planCreate = ctrl.plans(bobTid, {
    action: 'create',
    title: 'Auth Cleanup',
    slug: 'auth-cleanup',
    summary: 'Clean up auth flows',
    project: '@demo',
    bodyMarkdown: '# Auth Cleanup\n\nStep 1',
  })
  assert.equal(planCreate.ok, true)
  assert.equal(planCreate.status, 'applied')

  const planUpdate = ctrl.plans(bobTid, {
    action: 'update',
    planRef: '@plan:auth-cleanup',
    summary: 'Clean up auth & session flows',
  })
  assert.equal(planUpdate.ok, true)

  const planExport = ctrl.plans(bobTid, {
    action: 'export',
    planRef: '@plan:auth-cleanup',
    writeToProject: true,
  }) as {
    ok: boolean
    export?: { writtenPath?: string }
  }
  assert.equal(planExport.ok, true)
  assert.ok(planExport.export?.writtenPath && existsSync(planExport.export.writtenPath))

  assert.equal(
    ctrl.plans(bobTid, { action: 'transition', planRef: '@plan:auth-cleanup', op: 'archive' }).ok,
    true,
  )
  assert.equal(
    ctrl.plans(bobTid, { action: 'transition', planRef: '@plan:auth-cleanup', op: 'unarchive' }).ok,
    true,
  )

  const cancelPlanProp = ctrl.plans(bobTid, {
    action: 'transition',
    planRef: '@plan:auth-cleanup',
    op: 'cancel',
    reason: 'superseded',
  })
  assert.equal(cancelPlanProp.status, 'proposal_created')
  const cancelPlanConfirm = await hub.confirmProposal(String(cancelPlanProp.proposalId), {
    login: 'bob',
    admin: false,
  })
  assert.equal(cancelPlanConfirm.ok, true)

  const delPlanProp = ctrl.plans(bobTid, {
    action: 'transition',
    planRef: '@plan:auth-cleanup',
    op: 'delete',
  })
  assert.equal(delPlanProp.status, 'proposal_created')
  const delPlanConfirm = await hub.confirmProposal(String(delPlanProp.proposalId), {
    login: 'bob',
    admin: false,
  })
  assert.equal(delPlanConfirm.ok, true)
  assert.equal(hub.getPlan('auth-cleanup'), null)

  db.close()
  await hub.close()
  rmSync(dir, { recursive: true, force: true })
})

test('C4 mixed-intent E2E (L1 config update + route accept) and CLI graceful degradation', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-c4-e2e-'))
  const projDir = join(dir, 'billing')
  mkdirSync(projDir, { recursive: true })
  writeFileSync(join(projDir, 'index.ts'), 'export const ok = true\n', 'utf8')
  const dbPath = join(dir, 'hub.db')
  const session = new ScriptedMainSession()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: makeExecutor(),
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
    projects: [{ id: 'prj_billing', name: 'billing', kind: 'local', path: projDir }],
  })
  hub.users.add('alice', { admin: true })

  const db = new DatabaseSync(dbPath)

  // 1. Mixed-intent turn: L1 project upsert (set ownerRole) AND route(accept) in a single turn!
  session.onRoute = (cand, engine) => {
    const upd = engine.control!.projects(cand.triggerId, {
      action: 'upsert',
      name: '@billing',
      ownerRole: '@coder',
    })
    assert.equal(upd.ok, true)
    assert.equal(upd.status, 'applied')
    return [{ triggerId: cand.triggerId, decision: 'accept', project: 'billing', role: 'coder' }]
  }

  hub.receive(
    guiDirect(
      'alice',
      '把 @billing 的负责人改成 @coder，然后让 @coder 修复 index.ts',
      'req-mixed-1',
    ),
  )
  await hub.drain({ untilRunning: true })

  const tickets = db.prepare('SELECT id, placement FROM ticket').all() as {
    id: string
    placement: string
  }[]
  assert.equal(tickets.length, 1)
  const pl = JSON.parse(tickets[0].placement) as { project?: string; role?: string }
  assert.equal(pl.project, 'billing')
  assert.equal(pl.role, 'coder')
  const updatedProj = session.engine.control!.projects(
    (db.prepare('SELECT id FROM trigger LIMIT 1').get() as { id: string }).id,
    { action: 'list' },
  )
  // Trigger was already settled so guard blocks replay; verify project persisted via hub.inspect / setProjects state via fresh trigger
  assert.equal(updatedProj.ok, false)

  // 2. CLI graceful degradation: CLI ask trigger invokes sa_ui(open_file) & sa_ui(update_prefs) -> ok: true with cliFallback
  let openFileResult: Record<string, unknown> | undefined
  let prefsResult: Record<string, unknown> | undefined
  session.onRoute = async (cand, engine) => {
    openFileResult = await engine.control!.ui(cand.triggerId, {
      action: 'open_file',
      project: '@billing',
      path: 'index.ts',
      startLine: 1,
    })
    prefsResult = await engine.control!.ui(cand.triggerId, {
      action: 'update_prefs',
      prefs: { darkMode: 'dark' },
    })
    engine.reply(cand.threadId, 'CLI 降级已返回路径。')
    return [{ triggerId: cand.triggerId, decision: 'direct', note: 'control_direct' }]
  }

  hub.receive(cliAsk('alice', '打开 @billing 的 index.ts 并切暗色主题', 'req-cli-1'))
  await hub.drain()

  assert.equal(openFileResult?.ok, true)
  assert.equal(openFileResult?.delivered, 0)
  assert.ok((openFileResult?.cliFallback as { mode?: string })?.mode === 'cli_fallback')

  assert.equal(prefsResult?.ok, true)
  assert.equal(prefsResult?.delivered, 0)
  assert.ok((prefsResult?.cliFallback as { mode?: string })?.mode === 'cli_fallback')

  db.close()
  await hub.close()
  rmSync(dir, { recursive: true, force: true })
})
