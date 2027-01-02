// PlanSession (Per-Plan Orchestrator) Phase 1 acceptance tests:
// - Pre-allocated unique `plan.session_id` + `RoleConfig.id` rename/delete snapshots
// - Unified `/plan` drafting via `create_plan_session` & phase-gated read-only/write workspace
// - Direct `plan:<id>` routing (bypassing Global Router) & `continue_task` 0-new-ticket follow-ups
// - Strict `notify({ target })` ACL (`allowedNotifyTargets`, no hidden defaults/aliases)
// - Plan-level Lead-First 3-attempt cap on waiting child tickets -> escalate to `main`
// - Execution-phase `update_plan` / `patch_plan_step` mandatory `changeSummary` + `planChangeReceipt`
// - Mid-execution `request_plan_reapproval` gate (running child tickets intact, `notePlanStatus` guard)
// - Legacy DB `session_id` backfill, silent/failed fallback notifications, and `plans/activity`
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import type { AddressInfo } from 'node:net'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { openHub } from '../../src/hub/hub.ts'
import { createClientApi } from '../../src/api/http.ts'
import type { RoleCard, RoleEngine, RoleSessions } from '../../src/hub/orchestration/roles.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import type { SessionEngine } from '../../src/hub/session/types.ts'
import {
  MAX_PLAN_LEAD_CONTINUES,
  ScriptedPlanSessions,
  appendPlanDecisionInTx,
  type PlanContextPayload,
  type PlanEngine,
  type PlanSessions,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import { planCardInput } from '../../src/adapters/sessions/plan/plan-pi.ts'
import { planExtension, planPromptSections } from '../../src/adapters/sessions/plan/plan-tools.ts'
import { PLAN_UPDATE_CHANGE_KINDS } from '../../src/protocol/plans.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { appendConversation, planConversationScope } from '../../src/hub/store/conversation.ts'
import {
  PLAN_STATUS_CODE,
  planConversationContextItem,
  stripDecisionLogSection,
} from '../../src/hub/orchestration/plans/plans.ts'
import type { RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'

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
    id: 'role_orch0001',
    name: 'plan_orchestrator',
    prompt: 'Orchestrate FTC plans cleanly.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-4' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
  {
    id: 'role_code0001',
    name: 'coder',
    prompt: 'Implement cleanly.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-4' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
]

async function startApiServer(hub: ReturnType<typeof openHub>) {
  const clientApiHandlers = createClientApi(hub.apiDeps)
  const srv = createServer((req, res) => clientApiHandlers.clientApi(req, res))
  await new Promise<void>((r) => srv.listen(0, '127.0.0.1', () => r()))
  const port = (srv.address() as AddressInfo).port
  const api = async (
    path: string,
    token: string,
    body?: unknown,
    method: 'GET' | 'POST' = 'POST',
  ) => {
    const url =
      method === 'GET' && body && typeof body === 'object'
        ? `http://127.0.0.1:${port}/api/v1/${path}?${new URLSearchParams(
            Object.entries(body as Record<string, unknown>)
              .filter(([, v]) => v !== undefined)
              .map(([k, v]) => [k, String(v)]),
          )}`
        : `http://127.0.0.1:${port}/api/v1/${path}`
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
  return { srv, api }
}

test('1 & 2: pre-allocated session_id, RoleConfig.id rename/delete snapshots, unified /plan drafting, and phase-gated read-only/write unlock', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-draft-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine!: SessionEngine
  let draftedPlanId = 0
  let readOnlyDuringDraft: boolean | undefined
  let dispatchBlockedDuringDraft: boolean | undefined
  let readOnlyDuringExec: boolean | undefined
  const updatedRolesLog: RoleConfig[][] = []

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const c of candidates) {
        const res = routerEngine.createPlanSession!({
          triggerId: c.triggerId,
          title: 'FTC 编排计划',
          orchestratorRole: 'plan_orchestrator',
        })
        assert.equal(res.ok, true)
        if (res.ok) {
          draftedPlanId = res.planId
          assert.match(res.sessionId, /^plan_sess_/)
        }
      }
      return []
    },
  }

  const planSessions = new ScriptedPlanSessions((engine, card) => {
    if (card.kind === 'start_draft') {
      readOnlyDuringDraft = engine.isReadOnly(card.planId)
      const blocked = engine.dispatchTask(card.planId, { title: 'premature', instructions: 'nope' })
      dispatchBlockedDuringDraft = !blocked.ok
      assert.equal(
        engine.updatePlan(card.planId, { bodyMarkdown: '# FTC Plan Draft', summary: '草稿摘要' })
          .ok,
        true,
      )
      assert.equal(
        engine.setPlanSteps(card.planId, {
          steps: [{ stepKey: 's1', title: '核对仓归属', role: 'coder' }],
        }).ok,
        true,
      )
      engine.recordActivity(card.planId, 'draft-1', 'tool', 'submit_plan')
      assert.equal(engine.submitPlan(card.planId, { summary: '方案已就绪，请审批' }).ok, true)
    } else if (card.kind === 'approval_granted') {
      readOnlyDuringExec = engine.isReadOnly(card.planId)
      assert.equal(
        engine.notify(card.planId, {
          target: { kind: 'plan', planId: card.planId },
          kind: 'info',
          text: '已收到批准，开始统筹执行。',
        }).ok,
        true,
      )
    }
  })
  planSessions.updateRoles = (next) => updatedRolesLog.push([...next])

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: '步骤完成' })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. `/plan` creates Plan directly in PlanSession (no planningTicketId) with unique session_id.
    await api('instruct', token, {
      requestId: 'r-ps-1',
      text: '/plan 帮我编排 FTC 发布',
      mode: 'plan',
    })
    await hub.drain()

    assert.ok(draftedPlanId > 0)
    assert.equal(readOnlyDuringDraft, true, 'drafting must be strictly read-only')
    assert.equal(
      dispatchBlockedDuringDraft,
      true,
      'dispatch_task must be blocked before human approval',
    )

    const detail1 = await api('plans/detail', token, { planId: draftedPlanId }, 'GET')
    assert.equal(detail1.data.plan.status, 'pending_review')
    assert.equal(
      detail1.data.plan.planningTicketId,
      undefined,
      'unified PlanSession drafting creates no ephemeral planningTicketId',
    )
    assert.match(detail1.data.plan.sessionId, /^plan_sess_/)
    assert.equal(detail1.data.plan.orchestratorRoleId, 'role_orch0001')
    assert.equal(detail1.data.plan.orchestratorRole, 'plan_orchestrator')

    // Activity recorded via plan_activity endpoint.
    const act = await api('plans/activity', token, { planId: draftedPlanId }, 'GET')
    assert.equal(act.status, 200)
    assert.ok(act.data.items.some((i: any) => i.text === 'submit_plan'))

    // 2. Manual plans/create also gets a distinct unique session_id.
    const manual = await api('plans/create', token, {
      title: 'Manual Plan',
      orchestratorRoleId: 'role_orch0001',
    })
    assert.equal(manual.status, 200)
    assert.match(manual.data.plan.sessionId, /^plan_sess_/)
    assert.notEqual(manual.data.plan.sessionId, detail1.data.plan.sessionId)

    // 3. Role rename by stable id updates plan.orchestrator_role snapshot & notifies planSessions.updateRoles.
    hub.setRoles(
      'alice',
      ROLES.map((r) => (r.id === 'role_orch0001' ? { ...r, name: 'plan_lead' } : r)),
      { renamed: { from: 'plan_orchestrator', to: 'plan_lead' } },
    )
    assert.equal(updatedRolesLog.length, 1)
    const afterRename = await api('plans/detail', token, { planId: draftedPlanId }, 'GET')
    assert.equal(afterRename.data.plan.orchestratorRoleId, 'role_orch0001')
    assert.equal(afterRename.data.plan.orchestratorRole, 'plan_lead')

    // Deleting the role preserves readable snapshot on the plan.
    hub.setRoles(
      'alice',
      ROLES.filter((r) => r.id !== 'role_orch0001'),
      { force: true },
    )
    const afterDelete = await api('plans/detail', token, { planId: draftedPlanId }, 'GET')
    assert.equal(afterDelete.data.plan.orchestratorRole, 'plan_lead')

    // 4. Human approval unlocks executing + workspace writes (isReadOnly === false).
    const exec = await api('plans/execute', token, { planId: draftedPlanId, mode: 'auto' })
    assert.equal(exec.status, 200)
    await hub.drain()
    assert.equal(readOnlyDuringExec, false, 'executing phase must unlock workspace writes')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('3 & 4: plan:<id> direct routing bypasses Global Router, continue_task reuses existing ticket (0 new tickets), and notify enforces strict allowedNotifyTargets ACL', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-direct-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerRouteCalls = 0
  let childTicketId = ''
  const aclResults: Array<{ label: string; ok: boolean; error?: string }> = []

  const routerSession: MainSession = {
    bind() {},
    async route(candidates) {
      routerRouteCalls += candidates.length
      return []
    },
  }

  let planIdA = 0
  let planIdB = 0

  const planSessions = new ScriptedPlanSessions((engine, card) => {
    if (card.kind !== 'human_message') return
    const ctx = engine.planContext(card.planId)
    assert.ok(!('error' in ctx))
    const lastMsg = ctx.recentConversation.at(-1)?.text ?? ''

    if (lastMsg.includes('先核对吧')) {
      // Test strict notify ACL: missing target & cross-plan target must be rejected!
      const missingTarget = engine.notify(card.planId, {
        target: undefined,
        kind: 'reply',
        text: 'bad',
      })
      aclResults.push({
        label: 'missing',
        ok: missingTarget.ok,
        error: missingTarget.ok ? undefined : missingTarget.error,
      })
      const crossPlan = engine.notify(card.planId, {
        target: { kind: 'plan', planId: planIdB },
        kind: 'reply',
        text: 'bad',
      })
      aclResults.push({
        label: 'cross_plan',
        ok: crossPlan.ok,
        error: crossPlan.ok ? undefined : crossPlan.error,
      })

      // Valid reply to own plan:<id> -> 0 new tickets!
      const okReply = engine.notify(card.planId, {
        target: { kind: 'plan', planId: card.planId },
        kind: 'reply',
        text: '已核对完毕，均属 basic 组，无需建新工单。',
      })
      aclResults.push({ label: 'own_plan', ok: okReply.ok })
      return
    }

    if (lastMsg.includes('好，继续验证吧')) {
      // Continue existing ended child ticket in the SAME session (0 new tickets!).
      const cont = engine.continueTask(card.planId, {
        ticketId: childTicketId,
        instructions: '继续跑剩余验证场景',
        reopen: true,
      })
      assert.equal(cont.ok, true)
      if (cont.ok) assert.equal(cont.reopened, true)
    }
  })

  let roleFollowupCount = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: '第一轮验证完成' })
    } else if (card.kind === 'followup') {
      roleFollowupCount++
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: '第二轮验证完成' })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const pA = await api('plans/create', token, {
      title: 'Plan A',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: '初始验证', role: 'coder' }],
    })
    const pB = await api('plans/create', token, { title: 'Plan B' })
    planIdA = pA.data.plan.id
    planIdB = pB.data.plan.id

    // Execute Plan A so s1 creates 1 child ticket and finishes.
    const exec = await api('plans/execute', token, { planId: planIdA, mode: 'auto' })
    assert.equal(exec.status, 200)
    childTicketId = exec.data.createdTicketIds[0]
    await hub.drain()
    assert.equal(hub.tickets().length, 1)

    // 1. Send "先核对吧" via POST /api/v1/instruct with to: plan:<planIdA> -> bypasses Global Router!
    const msg1 = await api('instruct', token, {
      requestId: 'r-direct-1',
      text: '先核对吧',
      to: `plan:${planIdA}`,
    })
    assert.equal(msg1.status, 200)
    assert.equal(msg1.data.routedTo, 'plan_session')
    await hub.drain()

    assert.equal(routerRouteCalls, 0, 'plan:<id> messages must never invoke Global Router')
    assert.equal(hub.tickets().length, 1, 'Q&A reply in PlanSession must create 0 new tickets')
    assert.equal(aclResults.find((r) => r.label === 'missing')?.ok, false)
    assert.match(aclResults.find((r) => r.label === 'missing')?.error ?? '', /target is required/)
    assert.equal(aclResults.find((r) => r.label === 'cross_plan')?.ok, false)
    assert.match(aclResults.find((r) => r.label === 'cross_plan')?.error ?? '', /not allowed/)
    assert.equal(aclResults.find((r) => r.label === 'own_plan')?.ok, true)

    // 2. Send "好，继续验证吧" via POST /api/v1/plans/message -> continues SAME ticket!
    const msg2 = await api('plans/message', token, { planId: planIdA, text: '好，继续验证吧' })
    assert.equal(msg2.status, 200)
    await hub.drain()

    assert.equal(routerRouteCalls, 0)
    assert.equal(roleFollowupCount, 1, 'existing child ticket must receive followup')
    assert.equal(hub.tickets().length, 1, 'continuing child ticket must NOT create a second ticket')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('5, 6 & 7: Lead-First 3-attempt cap, execution update_plan changeSummary + planChangeReceipt, and request_plan_reapproval gate', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-gates-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })

  let capRejectedError = ''
  let missingChangeSummaryError = ''
  let blockedDispatchAfterReapprovalError = ''
  let planEngineRef!: PlanEngine

  const routerSession: MainSession = {
    bind() {},
    async route() {
      return []
    },
  }

  const planSessions = new ScriptedPlanSessions((engine, card) => {
    planEngineRef = engine
    if (card.kind === 'child_report' && card.status === 'waiting') {
      const attempt = engine.continueTask(card.planId, {
        ticketId: card.ticketId,
        instructions: `自动回答第 ${card.waitingAttempt} 次`,
      })
      if (!attempt.ok) {
        capRejectedError = attempt.error
        assert.equal(
          engine.notify(card.planId, {
            target: { kind: 'main' },
            kind: 'attention',
            needsPerson: true,
            ticketId: card.ticketId,
            text: `子工单 ${card.ticketId} 连续提问超限，需人工介入。`,
          }).ok,
          true,
        )
      }
    }
  })

  let waitingRounds = 0
  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch' || card.kind === 'followup') {
      waitingRounds++
      // Keep asking waiting questions 4 times to hit the 3-attempt Lead-First cap.
      if (waitingRounds <= MAX_PLAN_LEAD_CONTINUES + 1) {
        await engine.report(card.ticketId, card.role, {
          status: 'waiting',
          summary: `第 ${waitingRounds} 次提问`,
        })
      } else {
        await engine.report(card.ticketId, card.role, { status: 'ready', summary: '最终完成' })
      }
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Gate Test Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [
        { stepKey: 's1', title: '步骤一', role: 'coder' },
        { stepKey: 's2', title: '步骤二', role: 'coder', dependsOn: ['s1'] },
      ],
    })
    const planId = created.data.plan.id
    await api('plans/execute', token, { planId, mode: 'auto' })
    await hub.drain()

    // 5. Lead-First cap hit on 4th waiting report -> rejected & escalated to main.
    assert.match(capRejectedError, /Lead-First auto-continue cap/)
    const mainConvBeforeUpdate = await api('conversation', token, { to: 'main' }, 'GET')
    const mainNoticesBefore = mainConvBeforeUpdate.data.items.filter(
      (i: any) => i.planNotice?.planId === planId,
    )
    assert.equal(
      mainNoticesBefore.length,
      1,
      'only the escalated attention notice should appear in main',
    )
    assert.equal(mainNoticesBefore[0].planNotice.needsPerson, true)

    // 6. Spec-only update_plan / patch_plan_step in executing: requires changeKind + changeSummary, bumps version, writes planChangeReceipt to plan:<id>, keeps main quiet.
    const missingKind = planEngineRef.updatePlan(planId, {
      bodyMarkdown: '# Updated without kind',
      changeSummary: '补充说明',
    })
    assert.equal(missingKind.ok, false)
    if (!missingKind.ok) assert.match(missingKind.error, /changeKind is required/)

    const badKind = planEngineRef.updatePlan(planId, {
      bodyMarkdown: '# Updated with invalid kind',
      changeKind: 'progress_update' as any,
      changeSummary: '进度同步',
    })
    assert.equal(badKind.ok, false)
    if (!badKind.ok)
      assert.match(
        badKind.error,
        /scope_change, approach_change, acceptance_change, spec_correction/,
      )

    const badUp = planEngineRef.updatePlan(planId, {
      bodyMarkdown: '# Updated without summary',
      changeKind: 'acceptance_change',
    })
    assert.equal(badUp.ok, false)
    missingChangeSummaryError = badUp.ok ? '' : badUp.error
    assert.match(missingChangeSummaryError, /changeSummary is required/)

    const okUp = planEngineRef.updatePlan(planId, {
      bodyMarkdown: '# Updated v2',
      changeKind: 'acceptance_change',
      changeSummary: '补充边界条件说明',
    })
    assert.equal(okUp.ok, true)
    const okPatch = planEngineRef.patchPlanStep(planId, {
      stepKey: 's3',
      title: '新增回归步骤',
      role: 'coder',
      dependsOn: ['s2'],
      changeSummary: '追加 s3 回归检查',
    })
    assert.equal(okPatch.ok, true)

    const planConv = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const receipts = planConv.data.items.filter((i: any) => i.planChangeReceipt)
    assert.equal(receipts.length, 2)
    assert.equal(receipts[0].planChangeReceipt.changeSummary, '补充边界条件说明')
    assert.equal(receipts[1].planChangeReceipt.stepsChanged[0], '+ s3: 新增回归步骤')

    const mainConvAfterUpdate = await api('conversation', token, { to: 'main' }, 'GET')
    assert.equal(
      mainConvAfterUpdate.data.items.length,
      mainConvBeforeUpdate.data.items.length,
      'routine plan updates must NOT interrupt main session',
    )

    // 7. Mid-execution request_plan_reapproval: transitions to pending_review, blocks new dispatch, keeps pending_review even if child finishes, and resumes on human re-approval.
    const reapp = planEngineRef.requestPlanReapproval(planId, {
      reason: '发现需要跨组改仓库，需推翻原方案重新确认',
      changeSummary: '推翻原只改 basic 组方案',
    })
    assert.equal(reapp.ok, true)

    const detailPending = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detailPending.data.plan.status, 'pending_review')
    assert.match(detailPending.data.plan.pendingReapprovalReason, /跨组改仓库/)

    const blockedDisp = planEngineRef.dispatchTask(planId, {
      title: 'blocked',
      instructions: 'should fail',
    })
    assert.equal(blockedDisp.ok, false)
    blockedDispatchAfterReapprovalError = blockedDisp.ok ? '' : blockedDisp.error
    assert.match(blockedDispatchAfterReapprovalError, /pending_review/)

    // Main session received needsPerson re-approval card.
    const mainConvAfterReapp = await api('conversation', token, { to: 'main' }, 'GET')
    const reappCard = mainConvAfterReapp.data.items.find(
      (i: any) => i.planCard?.planId === planId && i.planCard?.reapprovalReason,
    )
    assert.ok(reappCard, 'main session must receive re-approval PlanCard')

    // Human re-approves via plans/execute -> clears pendingReapprovalReason and resumes executing.
    const resume = await api('plans/execute', token, { planId, mode: 'auto' })
    assert.equal(resume.status, 200)
    await hub.drain()
    const detailResumed = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detailResumed.data.plan.pendingReapprovalReason, undefined)
    assert.notEqual(detailResumed.data.plan.status, 'pending_review')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('8: legacy DB session_id backfill and silent PlanSession turn fallback to plan:<id> & main', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-fallback-'))
  const dbPath = tempDbPath()

  // Seed a legacy pre-session_id plan row directly in SQLite before openHub.
  const rawDb = new DatabaseSync(dbPath)
  rawDb.exec(`
    CREATE TABLE plan (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      slug TEXT NOT NULL UNIQUE,
      title TEXT NOT NULL,
      summary TEXT NOT NULL DEFAULT '',
      body_markdown TEXT NOT NULL DEFAULT '',
      status INTEGER NOT NULL DEFAULT 2,
      project_id TEXT,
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
    INSERT INTO plan (slug, title, status, initiator, created_at, updated_at)
    VALUES ('legacy-plan', 'Legacy Plan', 2, 'alice', 1000, 1000);
  `)
  rawDb.close()

  // Verify openStore backfills session_id cleanly.
  const migratedDb = openStore(dbPath)
  const legacyRow = migratedDb
    .prepare('SELECT id, session_id FROM plan WHERE slug = ?')
    .get('legacy-plan') as {
    id: number
    session_id: string | null
  }
  assert.match(legacyRow.session_id ?? '', /^plan_sess_/)
  migratedDb.close()

  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    bind() {},
    async route() {
      return []
    },
  }
  // Silent PlanSession that takes NO action on human_message -> must trigger fallback notice!
  const silentPlanSessions = new ScriptedPlanSessions(() => {
    // intentionally do nothing
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    planSessions: silentPlanSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const res = await api('plans/message', token, { planId: legacyRow.id, text: '还在吗？' })
    assert.equal(res.status, 200)
    assert.equal(res.data.sessionId, legacyRow.session_id)
    await hub.drain()

    const planConv = await api('conversation', token, { to: `plan:${legacyRow.id}` }, 'GET')
    assert.ok(
      planConv.data.items.some((i: any) => i.status === 'failed' && i.text.includes('未输出回复')),
      'silent PlanSession turn must emit fallback message in plan:<id>',
    )
    const mainConv = await api('conversation', token, { to: 'main' }, 'GET')
    assert.ok(
      mainConv.data.items.some(
        (i: any) => i.planNotice?.planId === legacyRow.id && i.planNotice?.needsPerson === true,
      ),
      'silent PlanSession turn must also escalate fallback attention notice to main',
    )
  } finally {
    srv.close()
    await hub.close()
  }
})

// A pasted image in the plan channel is stored on the plan conversation item the same way a
// main-session message keeps it, so the GUI can echo the thumbnail back and the plan session
// sees the attachment instead of a text-only message.
const PNG_1PX =
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='

test('plans/message keeps pasted images on the plan channel item, including image-only messages', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-image-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    async route(candidates) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
  }
  const planSessions = new ScriptedPlanSessions(() => {})
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions: new ScriptedRoleSessions(async () => {}),
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'Plan with an image',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'step', role: 'coder' }],
    })
    const planId = created.data.plan.id

    const withText = await api('plans/message', token, {
      planId,
      text: '这两个卡着的任务，应该可以过来？',
      requestId: 'plan-img-1',
      images: [{ data: PNG_1PX, mimeType: 'image/png' }],
    })
    assert.equal(withText.status, 200)

    const imageOnly = await api('plans/message', token, {
      planId,
      text: '',
      requestId: 'plan-img-2',
      images: [{ data: PNG_1PX, mimeType: 'image/png' }],
    })
    assert.equal(imageOnly.status, 200, 'an image-only plan message is accepted')

    // The same channel reached through the main composer (`instruct` with `to: plan:<id>`).
    const fromMain = await api('instruct', token, {
      to: `plan:${planId}`,
      text: '从主会话转发',
      requestId: 'plan-img-3',
      images: [{ data: PNG_1PX, mimeType: 'image/png' }],
    })
    assert.equal(fromMain.status, 200)
    assert.equal(fromMain.data.routedTo, 'plan_session')

    const planConv = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const people = (
      planConv.data.items as {
        speaker: string
        text: string
        images?: { data: string; mimeType: string; path?: string }[]
      }[]
    ).filter((i) => i.speaker === 'person')
    assert.equal(people.length, 3)
    assert.equal(people[0].images?.[0].data, PNG_1PX)
    assert.equal(people[0].images?.[0].mimeType, 'image/png')
    assert.ok(!('path' in people[0].images![0]), 'the host path stays out of client payloads')
    assert.equal(people[1].text, '')
    assert.equal(people[1].images?.length, 1)
    assert.equal(people[2].images?.length, 1)

    // The persisted copy is what the plan session and its workers read; the conversation
    // entry above carries only the base64 the GUI renders.
    const stored = join(dirname(dbPath), 'attachments', 'plan-img-1', 'plan-img-1-0.png')
    assert.equal(readFileSync(stored).toString('base64'), PNG_1PX)
    const storedFromMain = join(dirname(dbPath), 'attachments', 'plan-img-3', 'plan-img-3-0.png')
    assert.equal(readFileSync(storedFromMain).toString('base64'), PNG_1PX)

    await hub.drain()
    const cards = planSessions.received.filter((c) => c.kind === 'human_message')
    assert.equal(cards.length, 3)
    assert.equal(cards[0].kind, 'human_message')
    assert.equal(cards[0].kind === 'human_message' ? cards[0].images?.[0].path : undefined, stored)
    assert.equal(
      cards[0].kind === 'human_message' ? cards[0].images?.[0].mimeType : undefined,
      'image/png',
    )
    assert.equal(
      cards[2].kind === 'human_message' ? cards[2].images?.[0].path : undefined,
      storedFromMain,
    )

    // Dot-segment requestIds are rejected with 400 and never write outside attachmentsDir.
    const hubDir = dirname(dbPath)
    for (const badId of ['.', '..']) {
      const badRes = await api('plans/message', token, {
        planId,
        text: 'bad dot requestId',
        requestId: badId,
        images: [{ data: PNG_1PX, mimeType: 'image/png' }],
      })
      assert.equal(badRes.status, 400, `expected 400 for requestId=${JSON.stringify(badId)}`)
      assert.equal(badRes.data.error, 'bad request id')
      assert.equal(existsSync(join(hubDir, `${badId}-0.png`)), false)
    }
    assert.deepEqual(
      readdirSync(hubDir).filter((name) => name.endsWith('.png')),
      [],
      'no image files may be written to the hub data directory',
    )

    // Legitimate dotted requestId remains accepted and confined inside attachmentsDir.
    const dottedRes = await api('plans/message', token, {
      planId,
      text: 'dotted requestId',
      requestId: 'plan.v1',
      images: [{ data: PNG_1PX, mimeType: 'image/png' }],
    })
    assert.equal(dottedRes.status, 200)
    assert.equal(existsSync(join(hubDir, 'attachments', 'plan.v1', 'plan.v1-0.png')), true)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('plan conversation context marks image-only human messages instead of dropping them', () => {
  const db = openStore(tempDbPath())
  const now = 1_700_000_000_000
  const c = { db, now: () => now }
  db.prepare(
    "INSERT INTO plan (id, slug, title, initiator, status, created_at, updated_at) VALUES (7, 'p-img', 'P', 'alice', ?, ?, ?)",
  ).run(PLAN_STATUS_CODE.executing, now, now)
  appendConversation(
    db,
    c.now,
    {
      speaker: 'person',
      author: 'alice',
      text: '',
      planId: 7,
      to: planConversationScope(7),
      images: [{ data: 'iVBORw0KGgo=', mimeType: 'image/png', bytes: 8 }],
    },
    undefined,
  )
  const item = planConversationContextItem(c, 7)
  assert.ok(item, 'an image-only message still yields a context item')
  assert.match(item.text, /\[1 image\(s\)\]/)
})

test('a human plan card with pasted images reaches the PlanSession as image content plus file paths', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'sa-plan-card-img-'))
  const file = join(dir, 'shot.png')
  writeFileSync(file, Buffer.from(PNG_1PX, 'base64'))

  const parts = await planCardInput({
    kind: 'human_message',
    planId: 1,
    messageId: 2,
    actor: 'alice',
    source: 'plan_channel',
    images: [{ path: file, mimeType: 'image/png', bytes: Buffer.from(PNG_1PX, 'base64').length }],
  })
  assert.ok(Array.isArray(parts), 'the card travels as text + image parts')
  assert.equal(parts[0].type, 'text')
  assert.match(parts[0].text, /"kind":"human_message"/)
  assert.ok(parts[0].text.includes(file), 'the card names the stored file so a worker can read it')
  assert.deepEqual(parts[1], { type: 'image', data: PNG_1PX, mimeType: 'image/png' })

  // A vanished attachment or a card without images stays plain text instead of failing the turn.
  const missing = await planCardInput({
    kind: 'human_message',
    planId: 1,
    messageId: 2,
    actor: 'alice',
    source: 'plan_channel',
    images: [{ path: join(dir, 'gone.png'), mimeType: 'image/png', bytes: 8 }],
  })
  assert.equal(typeof missing, 'string')
  assert.equal(
    typeof (await planCardInput({ kind: 'recovery', planId: 1, recoveredAt: 5 })),
    'string',
  )
})

test('plan summary/detail exposes sessionActive while PlanSession turn is in flight and clears stale flags on openHub', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-active-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'done' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    bind() {},
    async route() {
      return []
    },
  }

  let releaseTurn: (() => void) | undefined
  let turnEntered: (() => void) | undefined
  const turnEnteredPromise = new Promise<void>((r) => {
    turnEntered = r
  })
  const turnGate = new Promise<void>((r) => {
    releaseTurn = r
  })

  const planSessions = new ScriptedPlanSessions(async (engine, card) => {
    if (card.kind === 'human_message') {
      turnEntered?.()
      await turnGate
      engine.notify(card.planId, {
        target: { kind: 'plan', planId: card.planId },
        kind: 'reply',
        text: '已处理完毕',
      })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  let planId = 0
  try {
    const created = await api('plans/create', token, {
      title: 'Session Active Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'step 1', role: 'coder' }],
    })
    planId = created.data.plan.id
    assert.equal(created.data.plan.sessionActive, false)

    const sendRes = await api('plans/message', token, { planId, text: '帮我改一下方案' })
    assert.equal(sendRes.status, 200)

    // Immediately after plans/message enqueues the plan_card effect, sessionActive is already true.
    const detailWhileQueued = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detailWhileQueued.data.plan.sessionActive, true)

    // Start draining so the PlanSession handler runs and pauses on turnGate.
    const draining = hub.drain()
    await turnEnteredPromise
    const detailActive = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detailActive.data.plan.sessionActive, true)
    const listActive = await api('plans', token, {}, 'GET')
    assert.equal(listActive.data.plans.find((p: any) => p.id === planId)?.sessionActive, true)

    // Release the turn and finish draining -> sessionActive flips back to false.
    releaseTurn?.()
    await draining

    const detailAfter = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detailAfter.data.plan.sessionActive, false)
  } finally {
    releaseTurn?.()
    srv.close()
    await hub.close()
  }

  // Simulate a stale plan_session_active row left by a crash, then reopen Hub -> must be cleared.
  const rawDb = openStore(dbPath)
  rawDb
    .prepare('INSERT OR REPLACE INTO hub_state (key, value) VALUES (?, ?)')
    .run(`plan_session_active:${planId}`, '1')
  rawDb.close()

  const reopened = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    planSessions: new ScriptedPlanSessions(() => {}),
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token2 = reopened.users.add('bob', { admin: true })
  const srv2 = await startApiServer(reopened)
  try {
    const detailReopened = await srv2.api('plans/detail', token2, { planId }, 'GET')
    assert.equal(detailReopened.data.plan.sessionActive, false)
  } finally {
    srv2.srv.close()
    await reopened.close()
  }
})

test('conversation provenance: child_report, direct, forwarded, system origins + hostNotifiedChannels + legacy row backfill', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-origin-'))
  const dbPath = tempDbPath()
  let t = 5_000_000
  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'worker done' },
  ])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  let routerEngine: SessionEngine | undefined
  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(cards) {
      for (const card of cards) {
        if (card.triggerId) {
          routerEngine?.createPlanSession?.({
            triggerId: card.triggerId,
            title: 'Origin Test Plan',
            orchestratorRole: 'plan_orchestrator',
          })
        }
      }
      return []
    },
  }

  const toolResults: Record<string, any> = {}
  let latestContext: any
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    if (card.kind === 'start_draft') {
      engine.setPlanSteps(card.planId, {
        steps: [
          { stepKey: 's1', title: 'Step One', description: 'Run step one', role: 'coder' },
          {
            stepKey: 's2',
            title: 'Step Two',
            description: 'Optional follow-up',
            role: 'coder',
            dependsOn: ['s1'],
          },
        ],
      })
      toolResults.submitPlan = engine.submitPlan(card.planId, {
        summary: 'Draft submitted for approval',
        bodyMarkdown: '# Plan Body',
      })
      engine.notify(card.planId, {
        target: { kind: 'plan', planId: card.planId },
        kind: 'reply',
        text: 'PlanSession direct reply in plan channel',
      })
    } else if (card.kind === 'approval_granted' && card.approvalKind === 'execute') {
      engine.executeSteps(card.planId, { mode: 'auto', stepKeys: ['s1'] })
    } else if (card.kind === 'child_report') {
      latestContext = engine.planContext(card.planId)
      toolResults.updatePlan = engine.updatePlan(card.planId, {
        summary: 'Updated spec summary',
        changeKind: 'spec_correction',
        changeSummary: '修正计划摘要边界条件',
      })
      toolResults.notifyMain = engine.notify(card.planId, {
        target: { kind: 'main' },
        kind: 'attention',
        needsPerson: true,
        ticketId: card.ticketId,
        text: 'Need human confirmation on step s1',
      })
      toolResults.completePlan = engine.completePlanForAcceptance(card.planId, {
        completionSummary: 'All steps verified and ready for acceptance.',
      })
    }
  })

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary:
          '### 一句话结论\n\n步骤 s1 已通过所有核心测试。\n\n| 项 | 结果 |\n|---|---|\n| 单元测试 | PASS |',
      })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    planSessions,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)
  try {
    await api('instruct', token, { text: '/plan test provenance' })
    await hub.drain()
    const plansRes = await api('plans', token, {}, 'GET')
    const planId = plansRes.data.plans[0].id as number

    // Execute only step s1 so s2 stays unexpanded and plan remains executing when s1 reports.
    await api('plans/execute', token, { planId, mode: 'auto', stepKeys: ['s1'] })
    await hub.drain()

    // 1. Verify hostNotifiedChannels hints on host-notifying tools.
    assert.deepEqual(toolResults.submitPlan?.hostNotifiedChannels, ['main'])
    assert.deepEqual(toolResults.updatePlan?.hostNotifiedChannels, [`plan:${planId}`])
    assert.deepEqual(toolResults.completePlan?.hostNotifiedChannels, ['main'])

    // 2. Verify plan:<id> conversation origins.
    const planConv = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const planItems = planConv.data.items as any[]
    const directReply = planItems.find((i) => i.text === 'PlanSession direct reply in plan channel')
    assert.equal(directReply?.origin, 'direct')

    const childReport = planItems.find((i) => i.origin === 'child_report')
    assert.ok(childReport, 'child ticket report must be tagged origin: child_report')
    assert.equal(childReport.originMeta?.sourceKind, 'role')
    assert.equal(childReport.originMeta?.stepKey, 's1')
    assert.equal(childReport.originMeta?.stepTitle, 'Step One')
    assert.equal(childReport.originMeta?.role, 'coder')
    assert.ok(childReport.originMeta?.summary?.includes('步骤 s1 已通过所有核心测试'))
    assert.ok(
      childReport.text.includes('| 单元测试 | PASS |'),
      'full markdown text must be preserved',
    )

    const changeReceipt = planItems.find((i) => i.planChangeReceipt)
    assert.equal(changeReceipt?.origin, 'system')
    assert.equal(changeReceipt?.originMeta?.sourceKind, 'system')

    // 3. Verify planContext exposes origin on recentConversation.
    assert.ok(
      latestContext?.recentConversation?.some(
        (i: any) => i.origin === 'child_report' && i.stepKey === 's1',
      ),
      'planContext recentConversation must expose origin and stepKey',
    )

    // 4. Verify main conversation origins for planCard & planNotice.
    const mainConv = await api('conversation', token, { to: 'main' }, 'GET')
    const mainItems = mainConv.data.items as any[]
    const planCards = mainItems.filter((i) => i.planCard?.planId === planId)
    assert.ok(planCards.length >= 1)
    for (const pc of planCards) {
      assert.equal(pc.origin, 'forwarded')
      assert.equal(pc.originMeta?.sourceKind, 'plan')
    }
    const planNotice = mainItems.find((i) => i.planNotice?.planId === planId)
    assert.equal(planNotice?.origin, 'forwarded')
    assert.equal(planNotice?.originMeta?.sourceKind, 'plan')

    // 5. Verify legacy rows without `origin` are backfilled dynamically on read.
    const rawDb = openStore(dbPath)
    try {
      const legacyTicketId = childReport.ticketId as string
      rawDb.prepare('INSERT INTO conversation (body, at) VALUES (?, ?)').run(
        JSON.stringify({
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: legacyTicketId,
          to: `plan:${planId}`,
          status: 'ready',
          text: '# Legacy Child Report\n\nLegacy detail line.',
        }),
        t + 5000,
      )
      rawDb.prepare('INSERT INTO conversation (body, at) VALUES (?, ?)').run(
        JSON.stringify({
          speaker: 'router',
          author: 'router',
          to: 'main',
          status: 'failed',
          text: 'Legacy system failure notice',
        }),
        t + 6000,
      )
    } finally {
      rawDb.close()
    }
    const planConvWithLegacy = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const legacyChild = (planConvWithLegacy.data.items as any[]).find((i) =>
      i.text.includes('Legacy Child Report'),
    )
    assert.equal(legacyChild?.origin, 'child_report')
    assert.equal(legacyChild?.originMeta?.stepKey, 's1')
    assert.ok(legacyChild?.originMeta?.summary?.includes('Legacy Child Report'))

    const mainConvWithLegacy = await api('conversation', token, { to: 'main' }, 'GET')
    const legacySys = (mainConvWithLegacy.data.items as any[]).find(
      (i) => i.text === 'Legacy system failure notice',
    )
    assert.equal(legacySys?.origin, 'system')
  } finally {
    srv.close()
    await hub.close()
  }
})

test('plan_context keeps the waking human message inside the harness 50KB tool-output bound, points at it explicitly, and caps the conversation window', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-ctxbound-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })

  let routerEngine: SessionEngine | undefined
  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const card of candidates) {
        if (card.triggerId) {
          routerEngine?.createPlanSession?.({
            triggerId: card.triggerId,
            title: 'Context Bound Plan',
            orchestratorRole: 'plan_orchestrator',
          })
        }
      }
      return []
    },
  }

  let contextOnLastHumanMessage: PlanContextPayload | undefined
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    if (card.kind === 'start_draft') {
      // A plan body far past the harness bound: whatever followed it in the payload used to be cut off.
      const updated = engine.updatePlan(card.planId, {
        bodyMarkdown: `# Plan\n\n${'x'.repeat(80_000)}`,
      })
      assert.equal(updated.ok, true)
      return
    }
    if (card.kind === 'human_message') {
      const ctx = engine.planContext(card.planId)
      assert.ok(!('error' in ctx))
      contextOnLastHumanMessage = ctx
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    planSessions,
    roleSessions: new ScriptedRoleSessions(async () => {}),
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)
  try {
    await api('instruct', token, { text: '/plan context bound' })
    await hub.drain()
    const planId = (await api('plans', token, {}, 'GET')).data.plans[0].id as number

    // More plan-channel rows than the window keeps, each longer than the per-entry text cap.
    for (let i = 0; i < 14; i++) {
      await api('plans/message', token, { planId, text: `filler ${i} ${'y'.repeat(400)}` })
      await hub.drain()
    }
    const newest = `帮我整理这个 bug 对 debug/DB 包/发布包的影响。${'z'.repeat(400)}`
    await api('plans/message', token, { planId, text: newest })
    await hub.drain()

    const ctx = contextOnLastHumanMessage
    assert.ok(ctx, 'the human_message turn must have read plan_context')

    // 1. pi-durable keeps the first 50KB of a tool result; the waking message must start inside that bound.
    const json = JSON.stringify(ctx, null, 2)
    const at = json.indexOf(newest)
    assert.ok(at >= 0, 'the waking human message must be in the payload')
    const prefixBytes = Buffer.byteLength(json.slice(0, at))
    assert.ok(
      prefixBytes < 50 * 1024,
      `the waking message must start within the first 50KB, started at ${prefixBytes} bytes`,
    )

    // 2. The card points at its own message explicitly instead of relying on array position.
    assert.equal(ctx.trigger?.card.kind, 'human_message')
    assert.equal(ctx.trigger?.message?.text, newest)

    // 3. Conversation and child Tickets lead; the Plan snapshot (and its large body) comes after them.
    assert.deepEqual(Object.keys(ctx).slice(0, 4), [
      'trigger',
      'recentConversation',
      'childTickets',
      'plan',
    ])

    // 4. The window stays chronological (oldest to newest) and bounded.
    assert.equal(ctx.recentConversation.length, 12)
    const ids = ctx.recentConversation.map((i) => i.id)
    assert.deepEqual(
      ids,
      [...ids].sort((a, b) => a - b),
    )
    assert.ok(
      ctx.recentConversation.some((i) => i.id === ctx.trigger?.message?.id),
      'the waking message must be inside the window',
    )
    for (const item of ctx.recentConversation) {
      assert.ok(item.text.length <= 241, `entry ${item.id} text must be capped`)
      assert.equal(item.truncated === true, item.chars > 240)
    }

    // 5. UI-oriented blocks stay out of the payload.
    assert.equal('artifacts' in ctx.plan, false)
    assert.equal('timeline' in ctx.plan, false)
    assert.equal('roleDetails' in ctx.plan, false)
    assert.ok(ctx.plan.bodyMarkdown.length > 80_000)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('10: inspectTask includes last 5 concise recentActivity entries while worker activity never wakes PlanSession or enters journal', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-act-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [
    { type: 'tool', name: 'Read', callId: 't-1', target: 'src/a.ts' },
    { type: 'tool_result', callId: 't-1', name: 'Read', ok: true, durationMs: 25 },
    { type: 'tool', name: 'Read', callId: 't-2', target: 'src/b.ts' },
    { type: 'tool_result', callId: 't-2', name: 'Read', ok: true, durationMs: 30 },
    { type: 'tool', name: 'Edit', callId: 't-3', target: 'src/c.ts' },
    { type: 'tool_result', callId: 't-3', name: 'Edit', ok: true, durationMs: 40 },
    { type: 'tool', name: 'Bash', callId: 't-4', target: 'npm test' },
    {
      type: 'tool_result',
      callId: 't-4',
      name: 'Bash',
      ok: false,
      durationMs: 500,
      detail: '1 test failed',
    },
    { type: 'text', text: 'Investigating assertion mismatch' },
    { type: 'thinking' },
    { type: 'tool', name: 'Edit', callId: 't-5', target: 'src/d.ts' },
    { type: 'tool_result', callId: 't-5', name: 'Edit', ok: true, durationMs: 15 },
    { type: 'report', status: 'ready', summary: 'Worker completed checks' },
  ])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    bind() {},
    async route() {
      return []
    },
  }

  let childTicketId = ''
  let inspectedOnWaiting: ReturnType<PlanEngine['inspectTask']> | undefined

  const planSessions = new ScriptedPlanSessions((engine, card) => {
    if (card.kind === 'child_report') {
      if (card.ticketId) {
        childTicketId = card.ticketId
        inspectedOnWaiting = engine.inspectTask(card.planId, card.ticketId)
        engine.notify(card.planId, {
          target: { kind: 'plan', planId: card.planId },
          kind: 'info',
          text: 'noted',
        })
      }
    }
  })

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      const spawned = engine.spawn(card.ticketId, card.role, { prompt: 'run checks' })
      assert.equal(spawned.ok, true)
    } else if (card.kind === 'worker_report') {
      await engine.report(card.ticketId, card.role, { status: 'ready', summary: 'Step done' })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    planSessions,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)
  try {
    const created = await api('plans/create', token, {
      title: 'Inspect Activity Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 's1', title: 'Fix module', role: 'coder' }],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number

    const exec = await api('plans/execute', token, { planId, mode: 'auto' })
    assert.equal(exec.status, 200)
    await hub.drain()

    // PlanSession wakes only twice: approval_granted and child_report (never per worker activity step).
    assert.deepEqual(
      planSessions.received.map((c) => c.kind),
      ['approval_granted', 'child_report'],
    )
    assert.ok(childTicketId)
    assert.ok(inspectedOnWaiting && inspectedOnWaiting.ok)
    const acts = inspectedOnWaiting.ticket.recentActivity
    assert.equal(acts.length, 5, 'inspectTask caps recentActivity at 5')
    assert.equal(acts[0].summary, 'Edit src/c.ts')
    assert.equal(acts[1].summary, 'Bash npm test — 1 test failed')
    assert.equal(acts[1].status, 'error')
    assert.equal(acts[2].summary, 'Investigating assertion mismatch')
    assert.equal(acts[3].kind, 'thinking')
    assert.equal(acts[3].summary, 'thinking')
    assert.equal(acts[4].summary, 'Edit src/d.ts')

    const db = new DatabaseSync(dbPath)
    const journalAct = db
      .prepare("SELECT COUNT(*) AS n FROM journal WHERE kind LIKE '%activity%'")
      .get() as { n: number }
    assert.equal(journalAct.n, 0)
    db.close()
  } finally {
    srv.close()
    await hub.close()
  }
})

test('update_plan guardrails: spec-only contract, no-op/shrink rejection, pending_acceptance block, rework status transition, and setPlanSteps receipt accuracy', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-guard-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })

  let routerEngine: SessionEngine | undefined
  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const card of candidates) {
        if (card.triggerId) {
          routerEngine?.createPlanSession?.({
            triggerId: card.triggerId,
            title: 'Spec Guard Plan',
            orchestratorRole: 'plan_orchestrator',
          })
        }
      }
      return []
    },
  }

  const longSpecBody = [
    '# 去掉 MessagingSDK 绕过上报 · 计划规范',
    '',
    '## 目标与范围',
    '- 仅修改 `mobile-app` 内的 `LiveActivityReporter`，删除双发与忽略 7009 的临时绕过逻辑。',
    '- 保持 `core-kit`、`im-kit`、`social-kit` 与 vendor 源码零改动；禁止在无用户确认下提交无关 DemoTools 本地噪音文件。',
    '',
    '## 技术方案',
    '- 保留 0.3s debounce 与串行写入通道，去掉固定 1s 写节流并保留失败短退避；7009 视为真实失败而非成功。',
    '- AutoResync 与 Core 台账职责分离：全量 resync 仅在非节流路径清台账重报，节流窗内只做差集补报。',
    '',
    '## 验收标准',
    '- 单元测试全绿；真机冷启、前台切换与同进程 Round2 上报均通过，且调试页显示「已上报」。',
  ].join('\n')

  let planEngineRef!: PlanEngine
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    planEngineRef = engine
    if (card.kind === 'start_draft') {
      // 1a. In drafting: free updatePlan without changeKind/changeSummary and free shrinking.
      assert.equal(
        engine.updatePlan(card.planId, {
          summary: 'Initial long draft summary',
          bodyMarkdown: `${longSpecBody}\n\n## 草拟补充\n${'补充细则 '.repeat(30)}`,
        }).ok,
        true,
      )
      assert.equal(
        engine.updatePlan(card.planId, {
          summary: 'Tightened draft summary',
          bodyMarkdown: longSpecBody,
        }).ok,
        true,
      )
      assert.equal(
        engine.setPlanSteps(card.planId, {
          steps: [{ stepKey: 's1', title: '实施修复', role: 'coder' }],
        }).ok,
        true,
      )
      assert.equal(engine.submitPlan(card.planId, {}).ok, true)
    } else if (card.kind === 'approval_granted' && card.approvalKind === 'execute') {
      assert.equal(engine.executeSteps(card.planId, { mode: 'auto', stepKeys: ['s1'] }).ok, true)
    }
  })

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      await engine.report(card.ticketId, card.role, {
        status: 'ready',
        summary: 'Implemented cleanly',
      })
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    planSessions,
    roleSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // Prompt & tool description contract check.
    const secs = planPromptSections({ planId: 1, role: ROLES[0], isReadOnly: false })
    const basePrompt = secs.stable.find((s) => s.id === 'base')!.text
    assert.match(basePrompt, /Plan Specification vs\. Execution Activity/)
    assert.match(basePrompt, /NEVER call `update_plan` for execution progress/)
    assert.match(basePrompt, /disabled in `pending_acceptance`/)
    for (const kind of PLAN_UPDATE_CHANGE_KINDS) {
      assert.ok(basePrompt.includes(kind), `planPromptSections must mention changeKind ${kind}`)
    }

    await api('instruct', token, { text: '/plan spec guard test' })
    await hub.drain()
    const plansRes = await api('plans', token, {}, 'GET')
    const planId = plansRes.data.plans[0].id as number

    // 1b. In pending_review: free updatePlan without changeKind/changeSummary.
    const pendingReviewEdit = planEngineRef.updatePlan(planId, {
      summary: 'Pending review clarified summary',
    })
    assert.equal(pendingReviewEdit.ok, true)

    // Execute s1 WITHOUT draining yet? Wait: executeSteps completes s1 immediately under ScriptedRoleSessions.
    // Let's keep s2 unexpanded first so plan stays in `executing` when s1 completes!
    const addS2InPendingReview = planEngineRef.setPlanSteps(planId, {
      steps: [
        { stepKey: 's1', title: '实施修复', role: 'coder' },
        { stepKey: 's2', title: '真机复验', role: 'coder', dependsOn: ['s1'] },
      ],
    })
    assert.equal(addS2InPendingReview.ok, true)

    await api('plans/execute', token, { planId, mode: 'auto', stepKeys: ['s1'] })
    await hub.drain()

    const execDetail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(execDetail.data.plan.status, 'executing')
    const versionAtExec = execDetail.data.plan.version as number

    // Append a long ## 决策记录 section to ensure shrinkage guard measures core body without decision log!
    const rawDb = openStore(dbPath)
    try {
      for (let i = 1; i <= 8; i++) {
        appendPlanDecisionInTx({ db: rawDb, now: () => (t += 1000) }, planId, {
          question: `决策问题 ${i}：是否保持白名单约束与真机复验要求？`,
          answer: `确认要求 ${i}：严格遵守。`,
          source: '人工',
        })
      }
    } finally {
      rawDb.close()
    }

    const withDecisions = (await api('plans/detail', token, { planId }, 'GET')).data.plan
      .bodyMarkdown as string
    assert.match(withDecisions, /## 决策记录/)
    assert.ok(stripDecisionLogSection(withDecisions).trim().length >= 300)

    // 2a. Executing: missing or invalid changeKind rejected.
    const noKindRes = planEngineRef.updatePlan(planId, {
      summary: 'Attempted status sync',
      changeSummary: 'sync status',
    })
    assert.equal(noKindRes.ok, false)
    if (!noKindRes.ok) {
      for (const kind of PLAN_UPDATE_CHANGE_KINDS) {
        assert.ok(noKindRes.error.includes(kind))
      }
    }

    const invalidKindRes = planEngineRef.updatePlan(planId, {
      summary: 'Attempted status sync',
      changeKind: 'progress_update' as any,
      changeSummary: 'sync status',
    })
    assert.equal(invalidKindRes.ok, false)

    // 2b. Executing: no-op updatePlan (unchanged fields) rejected; version unchanged; no receipt emitted.
    const noopRes = planEngineRef.updatePlan(planId, {
      summary: 'Pending review clarified summary',
      changeKind: 'spec_correction',
      changeSummary: 'nothing actually changed',
    })
    assert.equal(noopRes.ok, false)
    if (!noopRes.ok) assert.match(noopRes.error, /no plan fields changed/)
    assert.equal(
      (await api('plans/detail', token, { planId }, 'GET')).data.plan.version,
      versionAtExec,
    )

    // 2c. Executing: destructive shrink of core bodyMarkdown rejected without replaceBody: true (even with long ## 决策记录).
    const statusBlurb =
      '# 去掉 MessagingSDK 绕过上报\n\n## 状态\n已完成修复，HEAD @63e241977ee。\n\n## 刚清理\n本地删除了 2 个 untracked 文件。'
    const shrinkRes = planEngineRef.updatePlan(planId, {
      bodyMarkdown: statusBlurb,
      changeKind: 'spec_correction',
      changeSummary: '记录当前进度',
    })
    assert.equal(shrinkRes.ok, false)
    if (!shrinkRes.ok) assert.match(shrinkRes.error, /shrink the approved Plan specification/)
    const afterShrinkReject = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(afterShrinkReject.data.plan.version, versionAtExec)
    assert.ok((afterShrinkReject.data.plan.bodyMarkdown as string).includes('## 技术方案'))

    // 2d. Executing: in-place spec revision keeping >= 50% core length succeeds, preserves ## 决策记录, journals changeKind, emits receipt.
    const revisedSpecBody = longSpecBody.replace(
      '单元测试全绿；真机冷启、前台切换与同进程 Round2 上报均通过，且调试页显示「已上报」。',
      '单元测试全绿；真机冷启、前台切换与同进程 Round2 上报均通过，且调试页显示「已上报」（补充：需在非节流窗口复验）。',
    )
    const inPlaceOk = planEngineRef.updatePlan(planId, {
      bodyMarkdown: revisedSpecBody,
      changeKind: 'acceptance_change',
      changeSummary: '补充非节流窗口真机复验标准',
    })
    assert.equal(inPlaceOk.ok, true)
    const afterInPlace = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(afterInPlace.data.plan.version, versionAtExec + 1)
    assert.match(afterInPlace.data.plan.bodyMarkdown, /非节流窗口复验/)
    assert.match(afterInPlace.data.plan.bodyMarkdown, /## 决策记录/)

    const journalCheckDb = openStore(dbPath)
    try {
      const lastUpdated = journalCheckDb
        .prepare(
          "SELECT data FROM journal WHERE kind = 'plan.updated' AND json_extract(data, '$.planId') = ? ORDER BY seq DESC LIMIT 1",
        )
        .get(planId) as { data: string } | undefined
      assert.ok(lastUpdated)
      assert.equal(JSON.parse(lastUpdated.data).changeKind, 'acceptance_change')
    } finally {
      journalCheckDb.close()
    }

    // 2e. Executing: setPlanSteps emits planChangeReceipt with updatedFields: ['steps'] (NOT ['bodyMarkdown']).
    const setStepsOk = planEngineRef.setPlanSteps(planId, {
      steps: [
        { stepKey: 's1', title: '实施修复', role: 'coder' },
        { stepKey: 's2', title: '真机复验（非节流）', role: 'coder', dependsOn: ['s1'] },
      ],
      changeSummary: '明确 s2 覆盖非节流窗口',
    })
    assert.equal(setStepsOk.ok, true)
    const convAfterSet = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const receiptsAfterSet = (convAfterSet.data.items as any[]).filter((i) => i.planChangeReceipt)
    const latestReceipt = receiptsAfterSet[receiptsAfterSet.length - 1]
    assert.deepEqual(latestReceipt.planChangeReceipt.updatedFields, ['steps'])
    assert.equal(latestReceipt.planChangeReceipt.changeSummary, '明确 s2 覆盖非节流窗口')

    // 2f. Executing: explicit replaceBody: true permits intentional condensed rewrite while preserving ## 决策记录.
    const condensedOk = planEngineRef.updatePlan(planId, {
      bodyMarkdown: '# 精简版规范\n\n仅保留核心范围与验收标准。',
      changeKind: 'spec_correction',
      changeSummary: '精简规范正文',
      replaceBody: true,
    })
    assert.equal(condensedOk.ok, true)
    const afterCondense = await api('plans/detail', token, { planId }, 'GET')
    assert.match(afterCondense.data.plan.bodyMarkdown, /精简版规范/)
    assert.match(afterCondense.data.plan.bodyMarkdown, /## 决策记录/)

    // Execute remaining step s2 -> transitions plan into pending_acceptance.
    await api('plans/execute', token, { planId, mode: 'auto', stepKeys: ['s2'] })
    await hub.drain()
    const paDetail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(paDetail.data.plan.status, 'pending_acceptance')
    const versionAtPA = paDetail.data.plan.version as number
    const bodyAtPA = paDetail.data.plan.bodyMarkdown as string
    const receiptCountAtPA = (
      (await api('conversation', token, { to: `plan:${planId}` }, 'GET')).data.items as any[]
    ).filter((i) => i.planChangeReceipt).length

    // 3a. pending_acceptance: updatePlan is hard-rejected (e.g. after deleting unneeded untracked files).
    const paRejected = planEngineRef.updatePlan(planId, {
      summary: '本地删掉 core-kit untracked',
      bodyMarkdown: '# 已删本地噪音',
      changeKind: 'spec_correction',
      changeSummary: '按用户选择本地删除 core-kit 两个 untracked DemoTools',
      replaceBody: true,
    })
    assert.equal(paRejected.ok, false)
    if (!paRejected.ok) {
      assert.match(paRejected.error, /pending_acceptance/)
      assert.match(paRejected.error, /notify\(\)/)
      assert.match(paRejected.error, /patch_plan_step\(\)/)
    }
    const afterPaRejected = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(afterPaRejected.data.plan.version, versionAtPA)
    assert.equal(afterPaRejected.data.plan.bodyMarkdown, bodyAtPA)
    const receiptCountAfterPaReject = (
      (await api('conversation', token, { to: `plan:${planId}` }, 'GET')).data.items as any[]
    ).filter((i) => i.planChangeReceipt).length
    assert.equal(receiptCountAfterPaReject, receiptCountAtPA)

    // 3b. pending_acceptance: patchPlanStep appending a rework step succeeds and transitions status back to executing.
    const reworkStep = planEngineRef.patchPlanStep(planId, {
      stepKey: 's3_rework',
      title: '返工修复边界场景',
      role: 'coder',
      dependsOn: ['s2'],
      changeSummary: '用户验收反馈追加 s3_rework',
    })
    assert.equal(reworkStep.ok, true)
    const afterReworkPatch = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(afterReworkPatch.data.plan.status, 'executing')
    assert.equal(afterReworkPatch.data.plan.version, versionAtPA + 1)

    // Now back in executing, a legitimate updatePlan succeeds again.
    const postReworkSpecEdit = planEngineRef.updatePlan(planId, {
      summary: '含 s3_rework 返工范围的规范摘要',
      changeKind: 'scope_change',
      changeSummary: '纳入返工范围',
    })
    assert.equal(postReworkSpecEdit.ok, true)
  } finally {
    srv.close()
    await hub.close()
  }
})

test('Plan step tickets reporting a PR end cleanly without binding follows, unblock dependent steps, preserve PR deliverables, and never trigger PlanSession fallback', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-pr-follows-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000
  const PR_URL = 'https://github.com/acme/app/pull/1852'
  const PR_THREAD = 'github:acme/app#1852'

  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Pushed PR changes', pr: PR_URL },
  ])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    bind() {},
    async route(candidates) {
      return candidates.map((c) => ({
        triggerId: c.triggerId,
        decision: 'accept' as const,
        role: 'coder',
      }))
    },
  }

  let planEngineRef!: PlanEngine
  const childReportCards: Array<
    Extract<Parameters<PlanSessions['send']>[0], { kind: 'child_report' }>
  > = []
  // Intentionally silent on child_report (mirrors real Single-Voice behavior).
  const planSessions = new ScriptedPlanSessions((engine, card) => {
    planEngineRef = engine
    if (card.kind === 'child_report') childReportCards.push(card)
  })

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      assert.equal(
        engine.spawn(card.ticketId, card.role, { prompt: 'implement and push PR' }).ok,
        true,
      )
      return
    }
    if (card.kind === 'worker_report') {
      assert.equal(
        (
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            summary: `Done with ${PR_URL}`,
            pr: PR_URL,
          })
        ).ok,
        true,
      )
      return
    }
    if (card.kind === 'followup') {
      assert.equal(
        (
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            summary: 'Accepted legacy step receipt',
          })
        ).ok,
        true,
      )
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    planSessions,
    executor: runner,
    roles: ROLES,
    resolveDynamicArtifact: (url) => (url === PR_URL ? { threadId: PR_THREAD, url: PR_URL } : null),
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    const created = await api('plans/create', token, {
      title: 'PR Step Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [
        { stepKey: 's1', title: 'Step 1 PR', role: 'coder' },
        { stepKey: 's2', title: 'Step 2 PR', role: 'coder', dependsOn: ['s1'] },
      ],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number

    const execRes = await api('plans/execute', token, { planId, mode: 'auto' })
    assert.equal(execRes.status, 200)
    await hub.drain()

    const detail = await api('plans/detail', token, { planId }, 'GET')
    const s1TicketId = detail.data.plan.steps.find((s: any) => s.stepKey === 's1')
      ?.ticketId as string
    const s2TicketId = detail.data.plan.steps.find((s: any) => s.stepKey === 's2')
      ?.ticketId as string
    assert.ok(s1TicketId && s2TicketId)

    const s1 = hub.ticket(s1TicketId)
    const s2 = hub.ticket(s2TicketId)
    assert.equal(s1?.phase, 'ended', 's1 plan step ticket reporting a PR must auto-end')
    assert.deepEqual(s1?.follows, [], 's1 plan step ticket must not bind follows')
    assert.equal(s2?.phase, 'ended', 's2 dependent step must automatically unblock and end')
    assert.deepEqual(s2?.follows, [], 's2 plan step ticket must not bind follows')

    const rawDb = new DatabaseSync(dbPath)
    const prSubs = rawDb
      .prepare('SELECT ticket_id FROM subscription WHERE thread_id = ?')
      .all(PR_THREAD) as Array<{ ticket_id: string }>
    assert.deepEqual(prSubs, [], 'plan step tickets must not subscribe to PR thread')

    assert.equal(detail.data.plan.status, 'pending_acceptance')
    assert.equal(detail.data.plan.completedTaskCount, 2)
    assert.equal(detail.data.plan.totalTaskCount, 2)
    assert.ok(
      (detail.data.plan.artifacts as Array<{ pr?: string }>).some((a) => a.pr === PR_URL),
      'PR deliverable must remain visible in plan artifacts',
    )

    assert.equal(childReportCards.length, 2)
    assert.ok(
      childReportCards.every((c) => !c.needsPerson),
      'normal ready plan step child_report must not set needsPerson',
    )

    const planConv = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const mainConv = await api('conversation', token, { to: 'main' }, 'GET')
    for (const conv of [planConv.data.items as any[], mainConv.data.items as any[]]) {
      assert.equal(
        conv.some((i) => i.status === 'failed' || String(i.text ?? '').includes('未输出处理动作')),
        false,
        'silent PlanSession on normal PR step ready must not emit fallback error',
      )
    }

    // Legacy sub-case: simulate an existing plan step ticket stuck with an open follows entry.
    rawDb
      .prepare('UPDATE ticket SET ended = NULL, phase = ?, follows = ? WHERE id = ?')
      .run(
        'person/review',
        JSON.stringify([{ threadId: PR_THREAD, url: PR_URL, closed: false }]),
        s1TicketId,
      )
    rawDb
      .prepare('INSERT OR IGNORE INTO subscription (ticket_id, thread_id) VALUES (?, ?)')
      .run(s1TicketId, PR_THREAD)
    rawDb.close()

    const contRes = planEngineRef.continueTask(planId, {
      ticketId: s1TicketId,
      instructions: 'User accepted legacy step, close it.',
    })
    assert.equal(contRes.ok, true)
    await hub.drain()

    assert.equal(
      hub.ticket(s1TicketId)?.phase,
      'ended',
      'legacy plan step with open follows must end on ready re-report',
    )
    const planConvAfterLegacy = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const mainConvAfterLegacy = await api('conversation', token, { to: 'main' }, 'GET')
    for (const conv of [
      planConvAfterLegacy.data.items as any[],
      mainConvAfterLegacy.data.items as any[],
    ]) {
      assert.equal(
        conv.some((i) => i.status === 'failed' || String(i.text ?? '').includes('未输出处理动作')),
        false,
        'legacy plan step ready re-report must not emit PlanSession fallback error',
      )
    }

    // Standalone (non-Plan) ticket reporting the same PR must still bind follows and stay in person/review.
    const askRes = await api('instruct', token, {
      requestId: 'standalone-pr-1',
      text: 'standalone PR task',
    })
    assert.equal(askRes.status, 200)
    await hub.drain()

    const standalone = hub.tickets().find((x) => x.id !== s1TicketId && x.id !== s2TicketId)
    assert.ok(standalone)
    assert.equal(
      standalone.phase,
      'person/review',
      'standalone ticket reporting an open PR must stay in person/review',
    )
    assert.deepEqual(standalone.follows, [{ url: PR_URL, closed: false }])
  } finally {
    srv.close()
    await hub.close()
  }
})

test('PlanSession close_task accepts person/review ready child tickets without re-running the role, auto-unlocks downstream steps, marks turn acted, and enforces safety guardrails', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-close-task-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    bind() {},
    async route(candidates) {
      return candidates.map((c) => ({
        triggerId: c.triggerId,
        decision: 'accept' as const,
        role: 'coder',
      }))
    },
  }

  let planEngineRef!: PlanEngine
  let s1TicketId = ''
  let s2TicketId = ''
  let s1FollowupCount = 0
  let closeRes: ReturnType<PlanEngine['closeTask']> | undefined
  let planId = 0

  const planSessions = new ScriptedPlanSessions((engine, card) => {
    planEngineRef = engine
    if (
      card.kind === 'child_report' &&
      card.ticketId === s1TicketId &&
      card.status === 'ready' &&
      card.needsPerson
    ) {
      // Accept and close directly without calling notify() or continue_task().
      closeRes = engine.closeTask(card.planId, {
        ticketId: card.ticketId,
        reason: 'Output verified against confirmed requirements',
      })
    }
  })

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'followup' && card.ticketId === s1TicketId) {
      s1FollowupCount++
    }
    if (card.kind === 'dispatch') {
      if (!s1TicketId) {
        s1TicketId = card.ticketId
        assert.equal(
          (
            await engine.report(card.ticketId, card.role, {
              status: 'ready',
              needsDecision: true,
              summary: 'Ready for acceptance',
            })
          ).ok,
          true,
        )
        return
      }
      if (!s2TicketId) {
        s2TicketId = card.ticketId
      }
      assert.equal(
        (
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            summary: 'Step 2 done',
          })
        ).ok,
        true,
      )
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // Verify prompt documentation mentions close_task in both base and platform sections.
    const secs = planPromptSections({ planId: 1, role: ROLES[0], isReadOnly: false })
    assert.match(secs.stable.find((s) => s.id === 'base')?.text ?? '', /close_task/)
    assert.match(secs.stable.find((s) => s.id === 'platform')?.text ?? '', /close_task/)

    // 1. Happy path: s1 enters person/review (needsDecision: true), s2 waits in idle, close_task ends s1 and unlocks s2.
    const created = await api('plans/create', token, {
      title: 'Close Task Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [
        { stepKey: 's1', title: 'Step 1', role: 'coder' },
        { stepKey: 's2', title: 'Step 2', role: 'coder', dependsOn: ['s1'] },
      ],
    })
    assert.equal(created.status, 200)
    planId = created.data.plan.id as number

    const execRes = await api('plans/execute', token, { planId, mode: 'auto' })
    assert.equal(execRes.status, 200)
    s2TicketId = execRes.data.createdTicketIds.find((id: string) => id !== s1TicketId)
    await hub.drain()

    assert.equal(closeRes?.ok, true)
    if (closeRes?.ok) {
      assert.deepEqual(closeRes.unlockedTicketIds, [s2TicketId])
    }
    assert.equal(s1FollowupCount, 0, 'close_task must not re-run the role with a followup card')
    assert.equal(hub.ticket(s1TicketId)?.phase, 'ended')
    assert.deepEqual(hub.ticket(s1TicketId)?.ended, { reason: 'plan_accepted' })
    assert.equal(hub.ticket(s2TicketId)?.phase, 'ended')

    const detail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detail.data.plan.status, 'pending_acceptance')
    assert.equal(detail.data.plan.completedTaskCount, 2)
    assert.equal(detail.data.plan.totalTaskCount, 2)

    const planConv = await api('conversation', token, { to: `plan:${planId}` }, 'GET')
    const mainConv = await api('conversation', token, { to: 'main' }, 'GET')
    for (const conv of [planConv.data.items as any[], mainConv.data.items as any[]]) {
      assert.equal(
        conv.some((i) => i.status === 'failed' || String(i.text ?? '').includes('未输出处理动作')),
        false,
        'close_task must mark the PlanSession turn as acted and prevent fallback notices',
      )
    }

    // 2. Guardrails: empty reason, already ended, cross-plan/standalone, working, person/answer,
    //    person/failed, pending control_proposal, planningTicketId, drafting/pending_review plans.
    const emptyReason = planEngineRef.closeTask(planId, { ticketId: s1TicketId, reason: '   ' })
    assert.equal(emptyReason.ok, false)

    const alreadyEnded = planEngineRef.closeTask(planId, {
      ticketId: s1TicketId,
      reason: 'dup close',
    })
    assert.equal(alreadyEnded.ok, false)

    // Standalone ticket outside this plan
    await api('instruct', token, { requestId: 'outside-plan-1', text: 'outside task' })
    await hub.drain()
    const outsideTicket = hub.tickets().find((x) => x.id !== s1TicketId && x.id !== s2TicketId)!
    const crossPlan = planEngineRef.closeTask(planId, {
      ticketId: outsideTicket.id,
      reason: 'wrong plan',
    })
    assert.equal(crossPlan.ok, false)

    // Drafting plan rejected
    const draftCreated = await api('plans/create', token, {
      title: 'Draft Guard Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [{ stepKey: 'd1', title: 'Draft Step', role: 'coder' }],
    })
    const draftPlanId = draftCreated.data.plan.id as number
    const rawDb = new DatabaseSync(dbPath)
    rawDb
      .prepare('UPDATE plan SET status = ? WHERE id = ?')
      .run(PLAN_STATUS_CODE.drafting, draftPlanId)
    const draftRejected = planEngineRef.closeTask(draftPlanId, {
      ticketId: s1TicketId,
      reason: 'not approved',
    })
    assert.equal(draftRejected.ok, false)
    rawDb
      .prepare('UPDATE plan SET status = ? WHERE id = ?')
      .run(PLAN_STATUS_CODE.pending_review, draftPlanId)
    const pendingReviewRejected = planEngineRef.closeTask(draftPlanId, {
      ticketId: s1TicketId,
      reason: 'still pending_review',
    })
    assert.equal(pendingReviewRejected.ok, false)

    // Reopen s1 as various non-closable phases via DB fixtures and verify each is rejected.
    rawDb
      .prepare('UPDATE ticket SET ended = NULL, phase = ? WHERE id = ?')
      .run('working', s1TicketId)
    rawDb
      .prepare(
        'INSERT INTO hub_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      )
      .run(
        `role_session_active:${s1TicketId}`,
        JSON.stringify({ role: 'coder', cardKind: 'dispatch', at: t }),
      )
    const workingRejected = planEngineRef.closeTask(planId, {
      ticketId: s1TicketId,
      reason: 'try close working',
    })
    assert.equal(workingRejected.ok, false)
    rawDb.prepare('DELETE FROM hub_state WHERE key = ?').run(`role_session_active:${s1TicketId}`)

    // person/answer (waiting)
    const waitingRepId = Number(
      rawDb
        .prepare(
          'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
        )
        .run(
          s1TicketId,
          'A-wait',
          'waiting',
          JSON.stringify({ status: 'waiting', summary: 'need answer' }),
          t,
          'role',
        ).lastInsertRowid,
    )
    rawDb
      .prepare(
        'INSERT INTO hub_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      )
      .run(`role_final_report:${s1TicketId}`, JSON.stringify(waitingRepId))
    rawDb
      .prepare('UPDATE ticket SET ended = NULL, phase = ? WHERE id = ?')
      .run('person/answer', s1TicketId)
    const waitingRejected = planEngineRef.closeTask(planId, {
      ticketId: s1TicketId,
      reason: 'try close waiting',
    })
    assert.equal(waitingRejected.ok, false)

    // person/failed
    const failedRepId = Number(
      rawDb
        .prepare(
          'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
        )
        .run(
          s1TicketId,
          'A-fail',
          'failed',
          JSON.stringify({ status: 'failed', summary: 'boom' }),
          t,
          'role',
        ).lastInsertRowid,
    )
    rawDb
      .prepare(
        'INSERT INTO hub_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      )
      .run(`role_final_report:${s1TicketId}`, JSON.stringify(failedRepId))
    rawDb
      .prepare('UPDATE ticket SET ended = NULL, phase = ? WHERE id = ?')
      .run('person/failed', s1TicketId)
    const failedRejected = planEngineRef.closeTask(planId, {
      ticketId: s1TicketId,
      reason: 'try close failed',
    })
    assert.equal(failedRejected.ok, false)

    // person/review with pending control_proposal
    const readyRepId = Number(
      rawDb
        .prepare(
          'INSERT INTO report (ticket_id, assignment_id, status, data, at, origin) VALUES (?, ?, ?, ?, ?, ?)',
        )
        .run(
          s1TicketId,
          'A-ready',
          'ready',
          JSON.stringify({ status: 'ready', needsDecision: true, summary: 'ready' }),
          t,
          'role',
        ).lastInsertRowid,
    )
    rawDb
      .prepare(
        'INSERT INTO hub_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      )
      .run(`role_final_report:${s1TicketId}`, JSON.stringify(readyRepId))
    rawDb
      .prepare('UPDATE ticket SET ended = NULL, phase = ? WHERE id = ?')
      .run('person/review', s1TicketId)
    rawDb
      .prepare(
        `INSERT INTO control_proposal (id, trigger_id, actor, domain, action, risk_level, summary, diff_json, payload_json, status, created_at, expires_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .run(
        'prop_guard_1',
        'trig_guard_1',
        'alice',
        'roles',
        'update',
        'L2',
        'Pending proposal',
        JSON.stringify({ sourceTicketId: s1TicketId }),
        '{}',
        'pending',
        t,
        t + 600_000,
      )
    const proposalRejected = planEngineRef.closeTask(planId, {
      ticketId: s1TicketId,
      reason: 'try close with proposal',
    })
    assert.equal(proposalRejected.ok, false)
    if (!proposalRejected.ok) {
      assert.match(proposalRejected.error, /prop_guard_1/)
    }
    rawDb.prepare('DELETE FROM control_proposal WHERE id = ?').run('prop_guard_1')

    // planningTicketId rejected
    rawDb.prepare('UPDATE plan SET planning_ticket_id = ? WHERE id = ?').run(s1TicketId, planId)
    const planningPtRejected = planEngineRef.closeTask(planId, {
      ticketId: s1TicketId,
      reason: 'try close planning ticket',
    })
    assert.equal(planningPtRejected.ok, false)
    if (!planningPtRejected.ok) {
      assert.match(planningPtRejected.error, /planning ticket/)
    }
    rawDb.close()
  } finally {
    srv.close()
    await hub.close()
  }
})

test('close_task prompt enforces reverse topological order and stale ticket_deferred_start never restarts an already-run downstream step', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ps-close-topo-'))
  const dbPath = tempDbPath()
  let t = 1_700_000_000_000

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({
    agents: { 'w-coder': agent, 'w-arch': agent },
    profiles: PROFILES,
    workRoot,
  })
  const routerSession: MainSession = {
    bind() {},
    async route(candidates) {
      return candidates.map((c) => ({
        triggerId: c.triggerId,
        decision: 'accept' as const,
        role: 'coder',
      }))
    },
  }

  let planEngineRef!: PlanEngine
  let s1Id = ''
  let s2Id = ''
  const s2DispatchCards: RoleCard[] = []

  const planSessions = new ScriptedPlanSessions((engine) => {
    planEngineRef = engine
  })

  const roleSessions = new ScriptedRoleSessions(async (engine, card) => {
    if (card.kind === 'dispatch') {
      if (!s1Id) {
        s1Id = card.ticketId
        assert.equal(
          (
            await engine.report(card.ticketId, card.role, {
              status: 'ready',
              needsDecision: true,
              summary: 's1 awaiting review',
            })
          ).ok,
          true,
        )
        return
      }
      if (card.ticketId === s2Id) {
        s2DispatchCards.push(card)
      }
      return
    }
    if (card.kind === 'followup' && card.ticketId === s2Id) {
      assert.equal(
        (
          await engine.report(card.ticketId, card.role, {
            status: 'ready',
            needsDecision: true,
            summary: 's2 awaiting review',
          })
        ).ok,
        true,
      )
    }
  })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: routerSession,
    roleSessions,
    planSessions,
    executor: runner,
    roles: ROLES,
    now: () => (t += 1000),
  })
  const token = hub.users.add('alice', { admin: true })
  const { srv, api } = await startApiServer(hub)

  try {
    // 1. Verify prompt and tool description both specify reverse topological order.
    const secs = planPromptSections({ planId: 1, role: ROLES[0], isReadOnly: false })
    const baseText = secs.stable.find((s) => s.id === 'base')?.text ?? ''
    assert.match(baseText, /reverse topological order/i)
    assert.match(baseText, /downstream first/i)

    const ext = planExtension(() => ROLES[0], 1, planEngineRef)
    const closeTaskTool = (ext.tools ?? []).find((tool) => tool.name === 'close_task')
    assert.ok(closeTaskTool, 'close_task tool must be registered')
    assert.match(closeTaskTool.description, /reverse topological order/i)
    assert.match(closeTaskTool.description, /downstream Tickets before their upstream/i)

    // 2. Execute s1 -> s2 where s1 stops in person/review and s2 starts idle with ticket_deferred_start.
    const created = await api('plans/create', token, {
      title: 'Topo Close Plan',
      orchestratorRole: 'plan_orchestrator',
      steps: [
        { stepKey: 's1', title: 'Step 1', role: 'coder' },
        { stepKey: 's2', title: 'Step 2', role: 'coder', dependsOn: ['s1'] },
      ],
    })
    assert.equal(created.status, 200)
    const planId = created.data.plan.id as number

    const execRes = await api('plans/execute', token, { planId, mode: 'auto' })
    assert.equal(execRes.status, 200)
    s2Id = (execRes.data.createdTicketIds as string[]).find((id) => id !== s1Id)!
    await hub.drain()

    assert.equal(hub.ticket(s1Id)?.phase, 'person/review')
    assert.equal(hub.ticket(s2Id)?.phase, 'idle')

    const rawDb = new DatabaseSync(dbPath)
    const beforeFollowup = rawDb
      .prepare('SELECT value FROM hub_state WHERE key = ?')
      .get(`ticket_deferred_start:${s2Id}`) as { value: string } | undefined
    assert.ok(beforeFollowup, 'idle dependent step s2 must start with ticket_deferred_start')

    // 3. Early-start s2 via continueTask so both s1 and s2 sit in person/review.
    const contRes = planEngineRef.continueTask(planId, {
      ticketId: s2Id,
      instructions: 'start s2 early',
    })
    assert.equal(contRes.ok, true)
    await hub.drain()

    assert.equal(hub.ticket(s2Id)?.phase, 'person/review')
    const afterFollowup = rawDb
      .prepare('SELECT value FROM hub_state WHERE key = ?')
      .get(`ticket_deferred_start:${s2Id}`) as { value: string } | undefined
    assert.equal(
      afterFollowup,
      undefined,
      'deliverFollowUp must clear ticket_deferred_start once s2 starts',
    )

    // 4. Simulate a legacy DB row with stale ticket_deferred_start still present on s2,
    //    then close upstream s1 first: host guard must NOT re-dispatch s2.
    rawDb
      .prepare(
        'INSERT INTO hub_state (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      )
      .run(`ticket_deferred_start:${s2Id}`, JSON.stringify({ mode: 'role', role: 'coder' }))

    const closeS1 = planEngineRef.closeTask(planId, {
      ticketId: s1Id,
      reason: 'close upstream first',
    })
    assert.equal(closeS1.ok, true)
    if (closeS1.ok) {
      assert.deepEqual(
        closeS1.unlockedTicketIds,
        [],
        'closing s1 must not re-dispatch already-started s2',
      )
    }
    await hub.drain()

    assert.equal(
      s2DispatchCards.length,
      0,
      'stale ticket_deferred_start must never send a dispatch card to s2',
    )
    assert.equal(hub.ticket(s2Id)?.phase, 'person/review')
    const afterCloseS1 = rawDb
      .prepare('SELECT value FROM hub_state WHERE key = ?')
      .get(`ticket_deferred_start:${s2Id}`) as { value: string } | undefined
    assert.equal(
      afterCloseS1,
      undefined,
      'host guard must clean up stale ticket_deferred_start on s2',
    )
    rawDb.close()

    // 5. Closing s2 finishes the plan into pending_acceptance.
    const closeS2 = planEngineRef.closeTask(planId, { ticketId: s2Id, reason: 'close downstream' })
    assert.equal(closeS2.ok, true)
    await hub.drain()

    const detail = await api('plans/detail', token, { planId }, 'GET')
    assert.equal(detail.data.plan.status, 'pending_acceptance')
    assert.equal(detail.data.plan.completedTaskCount, 2)
  } finally {
    srv.close()
    await hub.close()
  }
})
