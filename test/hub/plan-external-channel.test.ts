// External Channel <-> PlanSession bidirectional bridge tests (Option A notify filtering):
// 1. Drafting ticket external channel/thread inheritance on submitPlanDraft + pre-migration fallback
//    (Plan #16 compatibility) + submitPlan / requestPlanReapproval / completePlanForAcceptance /
//    askUserQuestion mirroring without duplicate GUI conversation rows.
// 2. Option A notify(plan): silent on background child_report (needsPerson: false); mirrors on
//    notify(main), needsPerson: true, and external-woken human_message.
// 3. Outbound externalMessageId auto-binding -> inbound quoted reply resolves evalContext.boundPlan
//    -> forwardToPlan(approve/accept) confirmation receipts.
// 4. GUI-only Plan isolation (zero external outbox rows).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { openHub } from '../../src/hub/hub.ts'
import type { RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import type { Source } from '../../src/domain/source.ts'
import type { ChannelAddress, Trigger } from '../../src/domain/trigger.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import type { EvalContext, SessionEngine } from '../../src/hub/session/types.ts'
import {
  ScriptedPlanSessions,
  type PlanEngine,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import {
  resolveBoundPlanIdForThread,
  resolvePlanExternalChannel,
} from '../../src/hub/store/plan-state.ts'
import {
  completePlanForAcceptance,
  computePlanStatusCode,
  notePlanStatus,
  patchPlanStepInExecution,
  PLAN_STATUS_CODE,
  submitPlanDraft,
} from '../../src/hub/orchestration/plans/plans.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { addSubscription, insertTicket } from '../../src/hub/repos/tickets.ts'
import { insertPlan } from '../../src/hub/repos/plans.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'

const PROFILES: ProfileInfo[] = [
  {
    id: 'w-coder',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    capabilities: ['tools:write'],
  },
]

const ROLES: RoleConfig[] = [
  {
    id: 'role_orch0001',
    name: 'plan_orchestrator',
    prompt: 'Orchestrate plans.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-4' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
  {
    id: 'role_code0001',
    name: 'coder',
    prompt: 'Code cleanly.',
    model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-opus-4' },
    workers: ['w-coder'],
    collaboration: 'solo',
  },
]

interface SentMessage {
  address: ChannelAddress
  body: string
}

function makeExternalSource(
  name: string,
  sent: SentMessage[],
  nextExtId: () => string,
): Source<any> {
  return {
    name,
    capabilities: { humanChannel: true, supportsStructuredQuestion: false, isLocalGui: false },
    translate(ev: {
      id: string
      threadId: string
      integrationId: string
      chatId: string
      messageId: string
      actor: string
      text: string
    }) {
      const trig: Trigger = {
        id: ev.id,
        source: name,
        kind: 'message',
        threadId: ev.threadId,
        threadUrl: `ext://${name}/${ev.integrationId}/${ev.chatId}/${ev.messageId}`,
        guidance: `External ${name} test channel`,
        inPlace: true,
        actor: { login: ev.actor, human: true },
        addressed: 'direct',
        text: ev.text,
        channel: {
          source: name,
          integrationId: ev.integrationId,
          pluginAddress: { chatId: ev.chatId, messageId: ev.messageId },
        },
        meta: { integrationId: ev.integrationId },
      }
      return { kind: 'trigger', trigger: trig }
    },
    async send(address: ChannelAddress, body: string) {
      sent.push({ address, body })
      return { externalMessageId: nextExtId() }
    },
    resolveArtifact() {
      return null
    },
  }
}

function inspectDb(dbPath: string) {
  const db = new DatabaseSync(dbPath, { readOnly: true })
  const outbox = db
    .prepare('SELECT id, ticket_id, address, body FROM outbox ORDER BY id')
    .all() as Array<{
    id: number
    ticket_id: string | null
    address: string
    body: string
  }>
  const conv = db.prepare('SELECT id, body FROM conversation ORDER BY id').all() as Array<{
    id: number
    body: string
  }>
  const kvRows = db.prepare('SELECT key, value FROM hub_state').all() as Array<{
    key: string
    value: string
  }>
  const kvMap = new Map(kvRows.map((r) => [r.key, r.value]))
  db.close()
  return { outbox, conv, kv: (key: string) => kvMap.get(key) }
}

test('drafting ticket inheritance, pre-binding fallback (Plan #16), and lifecycle mirroring', async () => {
  const dbPath = tempDbPath()
  const db = openStore(dbPath)
  const now = () => 1_700_000_000_000
  const extChannel: ChannelAddress = {
    source: 'lark',
    integrationId: 'lark-cli',
    pluginAddress: { chatId: 'oc_chat1', messageId: 'om_root1' },
  }
  insertTicket(db, {
    id: 'T-draft16',
    shortName: 'plan-16-draft',
    mandate: { strength: 'explicit', basis: 'addressed', initiator: 'alice' },
    channel: extChannel,
    placement: {
      capability: 'coder.high',
      dataClass: 'approved_saas',
      initiator: 'alice',
      source: 'lark',
      mode: 'plan',
    },
    createdAt: now(),
  })
  const threadA = 'lark:lark-cli:oc_chat1:om_root1'
  const threadB = 'lark:lark-cli:oc_chat1:omt_thread_b'
  addSubscription(db, 'T-draft16', threadA)
  addSubscription(db, 'T-draft16', threadB)
  const planId = insertPlan(db, {
    sessionId: 'plan_sess_16',
    slug: 't-draft16-plan',
    title: 'Plan 16',
    summary: 'Draft summary',
    bodyMarkdown: '# Draft body',
    projectId: null,
    projectName: null,
    authorRole: 'plan_orchestrator',
    orchestratorRoleId: null,
    orchestratorRole: 'plan_orchestrator',
    planningTicketId: 'T-draft16',
    initiator: 'alice',
    status: 0,
    syncToProjectFile: false,
    createdAt: now(),
    updatedAt: now(),
  })

  // Before any explicit `plan_channel` / `plan_thread` KV row exists, fallback resolves both.
  assert.deepEqual(resolvePlanExternalChannel({ db }, planId), extChannel)
  assert.equal(resolveBoundPlanIdForThread({ db }, threadA), planId)
  assert.equal(resolveBoundPlanIdForThread({ db }, threadB), planId)

  // Submitting the draft copies the drafting ticket's external channel and subscription threads.
  const res = submitPlanDraft(
    {
      db,
      now,
      roles: ROLES,
      projects: [],
    } as any,
    planId,
    'plan_orchestrator',
  )
  assert.equal(res.ok, true)
  const storedChannel = db
    .prepare('SELECT value FROM hub_state WHERE key = ?')
    .get(`plan_channel:${planId}`) as { value: string } | undefined
  assert.ok(storedChannel)
  assert.deepEqual(JSON.parse(storedChannel.value), extChannel)
  assert.equal(
    (
      db.prepare('SELECT value FROM hub_state WHERE key = ?').get(`plan_thread:${threadA}`) as
        | { value: string }
        | undefined
    )?.value,
    String(planId),
  )
  assert.equal(
    (
      db.prepare('SELECT value FROM hub_state WHERE key = ?').get(`plan_thread:${threadB}`) as
        | { value: string }
        | undefined
    )?.value,
    String(planId),
  )
  db.close()
})

test('external PlanSession bridge: externalMessageId binding, boundPlan routing, Option A notify, lifecycle mirrors, and Router receipts', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-ext-plan-'))
  const dbPath = tempDbPath()
  const sent: SentMessage[] = []
  let seq = 0
  const larkSrc = makeExternalSource('lark', sent, () => `om_bot_${++seq}`)
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'step done' }])
  const runner = new Runner({ agents: { 'w-coder': agent }, profiles: PROFILES, workRoot })

  let routerEngine!: SessionEngine
  let planEngineRef!: PlanEngine
  let evalOnQuoted: EvalContext | { error: string } | undefined
  let createdPlanId = 0
  let createdPlanSlug = ''

  const routerSession: MainSession = {
    bind(e) {
      routerEngine = e
    },
    async route(candidates) {
      for (const cand of candidates) {
        const ctx = routerEngine.evalContext(cand.triggerId)
        if ('error' in ctx) continue
        if (cand.triggerId === 'trig-create') {
          const res = routerEngine.createPlanSession!({
            triggerId: cand.triggerId,
            title: 'Discover Update',
            orchestratorRole: 'plan_orchestrator',
          })
          assert.equal(res.ok, true)
          if (res.ok) {
            createdPlanId = res.planId
            createdPlanSlug = res.slug
          }
        } else if (cand.triggerId === 'trig-quoted-msg') {
          evalOnQuoted = ctx
          const fwd = routerEngine.forwardToPlan!({
            triggerId: cand.triggerId,
            planRef: ctx.boundPlan!.id,
            humanIntent: 'message',
          })
          assert.equal(fwd.ok, true)
        } else if (cand.triggerId === 'trig-unrelated') {
          routerEngine.reply(ctx.threadId, 'Sure, general answer outside plan')
          routerEngine.route([
            { triggerId: cand.triggerId, decision: 'ignore', note: 'answered_via_reply' },
          ])
        } else if (cand.triggerId === 'trig-approve') {
          const fwd = routerEngine.forwardToPlan!({
            triggerId: cand.triggerId,
            planRef: ctx.boundPlan!.id,
            humanIntent: 'approve',
            stepKeys: ['s1'],
          })
          assert.equal(fwd.ok, true)
        } else if (cand.triggerId === 'trig-accept') {
          const fwd = routerEngine.forwardToPlan!({
            triggerId: cand.triggerId,
            planRef: ctx.boundPlan!.id,
            humanIntent: 'accept',
          })
          assert.equal(fwd.ok, true)
        }
      }
      return []
    },
  }

  const planSessions = new ScriptedPlanSessions((engine, card) => {
    planEngineRef = engine
    if (card.kind === 'start_draft') {
      assert.equal(
        engine.updatePlan(card.planId, { bodyMarkdown: '# Body', summary: 'Initial plan' }).ok,
        true,
      )
      assert.equal(
        engine.setPlanSteps(card.planId, {
          steps: [
            { stepKey: 's1', title: 'Do work', role: 'coder' },
            { stepKey: 's2', title: 'Optional follow-up', role: 'coder' },
          ],
        }).ok,
        true,
      )
      // External-woken start_draft -> Option A mirrors notify(plan)
      assert.equal(
        engine.notify(card.planId, {
          target: { kind: 'plan', planId: card.planId },
          kind: 'info',
          text: 'Drafting started from external message',
        }).ok,
        true,
      )
      assert.equal(
        engine.submitPlan(card.planId, { summary: 'Draft submitted for approval' }).ok,
        true,
      )
      assert.equal(
        engine.askUserQuestion!(card.planId, {
          questions: [{ id: 'q1', prompt: 'Proceed with branch?' }],
        }).ok,
        true,
      )
    } else if (card.kind === 'human_message') {
      // External-woken human_message -> Option A mirrors notify(plan)
      assert.equal(
        engine.notify(card.planId, {
          target: { kind: 'plan', planId: card.planId },
          kind: 'info',
          text: 'Received your external follow-up',
        }).ok,
        true,
      )
    } else if (card.kind === 'approval_granted') {
      // Background child_report is tested right after draining.
      assert.equal(
        engine.notify(card.planId, {
          target: { kind: 'main' },
          kind: 'milestone',
          text: 'Milestone pushed to main',
        }).ok,
        true,
      )
    }
  })

  let t = 1_700_000_000_000
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [larkSrc],
    mainSession: routerSession,
    planSessions,
    executor: runner,
    roles: ROLES,
    projects: [],
    now: () => (t += 1000),
    timing: { evalWaitMs: 0, relayWaitMs: 0 },
  })

  // 1) Inbound external /plan message -> createPlanSession receipt + draft + submit + askUserQuestion
  hub.receive({
    source: 'lark',
    id: 'trig-create',
    threadId: 'lark:lark-cli:oc_c1:om_in_1',
    integrationId: 'lark-cli',
    chatId: 'oc_c1',
    messageId: 'om_in_1',
    actor: 'alice',
    text: '/plan Discover Update',
  } as any)
  await hub.drain({ untilRunning: true })

  assert.ok(createdPlanId > 0)
  // First sent message (creation receipt) got om_bot_1 -> auto-bound threadId
  const quotedThread = 'lark:lark-cli:oc_c1:om_bot_1'
  assert.ok(
    sent.some(
      (m) =>
        m.body.includes(`[Plan #${createdPlanId} · @plan:${createdPlanSlug}]`) &&
        m.body.includes('已创建计划'),
    ),
  )
  assert.ok(sent.some((m) => m.body.includes('Drafting started from external message')))
  assert.ok(
    sent.some(
      (m) => m.body.includes('Draft submitted for approval') && m.body.includes('批准执行'),
    ),
  )
  assert.ok(sent.some((m) => m.body.includes('Proceed with branch?')))

  const snapAfterDraft = inspectDb(dbPath)
  assert.equal(snapAfterDraft.kv(`plan_thread:${quotedThread}`), String(createdPlanId))
  // Outbox mirror rows must NOT create duplicate router conversation rows.
  const dupConv = snapAfterDraft.conv.filter((c) => {
    const parsed = JSON.parse(c.body) as { origin?: string; text?: string }
    return parsed.origin === 'system' && parsed.text?.includes('Draft submitted for approval')
  })
  assert.equal(dupConv.length, 0)

  // 2) Inbound reply quoting bot's outbound message -> evalContext.boundPlan resolves!
  hub.receive({
    source: 'lark',
    id: 'trig-quoted-msg',
    threadId: quotedThread,
    integrationId: 'lark-cli',
    chatId: 'oc_c1',
    messageId: 'om_in_2',
    actor: 'alice',
    text: 'Looks good, small note',
  } as any)
  await hub.drain({ untilRunning: true })

  assert.ok(evalOnQuoted && !('error' in evalOnQuoted))
  assert.equal(evalOnQuoted.boundPlan?.id, createdPlanId)
  assert.ok(sent.some((m) => m.body.includes('Received your external follow-up')))

  const snapAfterQuoted = inspectDb(dbPath)
  const quotedConvEntries = snapAfterQuoted.conv
    .map(
      (r) => ({ id: r.id, ...(JSON.parse(r.body) as Record<string, any>) }) as Record<string, any>,
    )
    .filter((e) => e.triggerId === 'trig-quoted-msg')
  assert.equal(
    quotedConvEntries.filter((e) => !e.to || e.to === 'main').length,
    0,
    'external message forwarded on a boundPlan thread must leave no orphan person bubble or receipt in main',
  )
  assert.equal(
    quotedConvEntries.filter((e) => e.to === `plan:${createdPlanId}` && e.speaker === 'person')
      .length,
    1,
    'forwarded external message must appear exactly once in plan:<id>',
  )

  // 2b) Unrelated external message on the same boundPlan thread handled directly in main
  // must materialize the deferred person bubble right before Router's reply.
  hub.receive({
    source: 'lark',
    id: 'trig-unrelated',
    threadId: quotedThread,
    integrationId: 'lark-cli',
    chatId: 'oc_c1',
    messageId: 'om_in_unrelated',
    actor: 'alice',
    text: 'Unrelated quick question',
  } as any)
  await hub.drain({ untilRunning: true })
  const snapAfterUnrelated = inspectDb(dbPath)
  const unrelatedMainEntries = snapAfterUnrelated.conv
    .map(
      (r) => ({ id: r.id, ...(JSON.parse(r.body) as Record<string, any>) }) as Record<string, any>,
    )
    .filter((e) => e.triggerId === 'trig-unrelated' && (!e.to || e.to === 'main'))
  assert.equal(unrelatedMainEntries.length, 2)
  assert.equal(unrelatedMainEntries[0].speaker, 'person')
  assert.equal(unrelatedMainEntries[0].text, 'Unrelated quick question')
  assert.equal(unrelatedMainEntries[1].speaker, 'router')
  assert.equal(unrelatedMainEntries[1].text, 'Sure, general answer outside plan')
  assert.ok(unrelatedMainEntries[0].id < unrelatedMainEntries[1].id)

  // 3) Option A notify filtering: background child_report (needsPerson: false) stays silent; needsPerson: true mirrors.
  const sentBeforeChild = sent.length
  planEngineRef.sessionStarted!(createdPlanId, {
    kind: 'child_report',
    planId: createdPlanId,
    ticketId: 'T-fake',
    reportId: 99,
    status: 'ready',
    needsPerson: false,
  })
  assert.equal(
    planEngineRef.notify(createdPlanId, {
      target: { kind: 'plan', planId: createdPlanId },
      kind: 'info',
      text: 'Silent background step note',
    }).ok,
    true,
  )
  assert.equal(
    planEngineRef.notify(createdPlanId, {
      target: { kind: 'plan', planId: createdPlanId },
      kind: 'attention',
      text: 'Urgent attention needed',
      needsPerson: true,
    }).ok,
    true,
  )
  planEngineRef.sessionEnded!(createdPlanId, {
    kind: 'child_report',
    planId: createdPlanId,
    ticketId: 'T-fake',
    reportId: 99,
    status: 'ready',
    needsPerson: false,
  })
  await hub.drain({ untilRunning: true })
  const childMirrorBodies = sent.slice(sentBeforeChild).map((m) => m.body)
  assert.ok(childMirrorBodies.every((b) => !b.includes('Silent background step note')))
  assert.ok(childMirrorBodies.some((b) => b.includes('Urgent attention needed')))

  // 3b) Handover turn (`plan_submitted`) on a Plan bound to an external channel mirrors notify(plan).
  const sentBeforeSubmitted = sent.length
  planEngineRef.sessionStarted!(createdPlanId, {
    kind: 'plan_submitted',
    planId: createdPlanId,
    ticketId: 'T-draft-handover',
    role: 'plan_orchestrator',
    version: 1,
  })
  assert.equal(
    planEngineRef.notify(createdPlanId, {
      target: { kind: 'plan', planId: createdPlanId },
      kind: 'info',
      text: 'Plan handed over from drafting ticket',
    }).ok,
    true,
  )
  planEngineRef.sessionEnded!(createdPlanId, {
    kind: 'plan_submitted',
    planId: createdPlanId,
    ticketId: 'T-draft-handover',
    role: 'plan_orchestrator',
    version: 1,
  })
  await hub.drain({ untilRunning: true })
  assert.ok(
    sent
      .slice(sentBeforeSubmitted)
      .some((m) => m.body.includes('Plan handed over from drafting ticket')),
  )

  // 4) Approve via quoted thread -> Router confirmation receipt; then requestPlanReapproval & completePlanForAcceptance mirror.
  hub.receive({
    source: 'lark',
    id: 'trig-approve',
    threadId: quotedThread,
    integrationId: 'lark-cli',
    chatId: 'oc_c1',
    messageId: 'om_in_3',
    actor: 'alice',
    text: '批准执行',
  } as any)
  await hub.drain()
  assert.ok(sent.some((m) => m.body.includes('已收到批准指令')))
  assert.ok(sent.some((m) => m.body.includes('Milestone pushed to main')))

  const reapp = planEngineRef.requestPlanReapproval(createdPlanId, {
    reason: 'Scope grew significantly',
  })
  assert.equal(reapp.ok, true)
  await hub.drain({ untilRunning: true })
  assert.ok(
    sent.some((m) => m.body.includes('Scope grew significantly') && m.body.includes('批准执行')),
  )

  // Re-approve step s1 (keeping s2 unexpanded so plan stays in executing) before completing for acceptance.
  const reexec = hub.executePlan(createdPlanId, {
    mode: 'auto',
    stepKeys: ['s1'],
    by: { login: 'alice', admin: true },
  })
  assert.equal(reexec.ok, true, reexec.ok ? '' : reexec.error)
  const comp = planEngineRef.completePlanForAcceptance(createdPlanId, {
    completionSummary: 'All tasks verified',
  })
  assert.equal(comp.ok, true, comp.ok ? '' : comp.error)
  await hub.drain({ untilRunning: true })
  assert.ok(sent.some((m) => m.body.includes('All tasks verified') && m.body.includes('验收通过')))

  // Accept via quoted thread -> Router acceptance receipt.
  hub.receive({
    source: 'lark',
    id: 'trig-accept',
    threadId: quotedThread,
    integrationId: 'lark-cli',
    chatId: 'oc_c1',
    messageId: 'om_in_4',
    actor: 'alice',
    text: '验收通过',
  } as any)
  await hub.drain({ untilRunning: true })
  assert.ok(sent.some((m) => m.body.includes('计划已验收通过并结项')))

  await hub.close()
})

test('GUI-only Plan produces zero external outbox rows', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-gui-plan-'))
  const dbPath = tempDbPath()
  const guiSent: SentMessage[] = []
  const guiSrc: Source<any> = {
    name: 'gui',
    capabilities: { humanChannel: true, supportsStructuredQuestion: true, isLocalGui: true },
    translate(ev: { id: string; text: string }) {
      return {
        kind: 'trigger',
        trigger: {
          id: ev.id,
          source: 'gui',
          kind: 'message',
          threadId: 'gui:main',
          threadUrl: 'superagent://gui/main',
          guidance: 'GUI channel',
          inPlace: true,
          actor: { login: 'alice', human: true },
          addressed: 'direct',
          text: ev.text,
          channel: { source: 'gui', thread: 'gui:main' },
          meta: { to: 'main' },
        },
      }
    },
    async send(address, body) {
      guiSent.push({ address, body })
    },
    resolveArtifact() {
      return null
    },
  }

  let routerEngine!: SessionEngine
  let guiPlanId = 0
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({ agents: { 'w-coder': agent }, profiles: PROFILES, workRoot })
  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [guiSrc],
    mainSession: {
      bind(e) {
        routerEngine = e
      },
      async route(candidates) {
        for (const cand of candidates) {
          if (cand.triggerId === 'trig-gui-plan') {
            const res = routerEngine.createPlanSession!({
              triggerId: cand.triggerId,
              title: 'GUI Only',
              orchestratorRole: 'plan_orchestrator',
            })
            assert.equal(res.ok, true)
            if (res.ok) guiPlanId = res.planId
          } else if (cand.triggerId === 'trig-gui-fwd') {
            const res = routerEngine.forwardToPlan!({
              triggerId: cand.triggerId,
              planRef: guiPlanId,
              humanIntent: 'message',
            })
            assert.equal(res.ok, true)
          }
        }
        return []
      },
    },
    planSessions: new ScriptedPlanSessions((engine, card) => {
      if (card.kind === 'start_draft') {
        assert.equal(
          engine.updatePlan(card.planId, { bodyMarkdown: '# GUI Body', summary: 'GUI summary' }).ok,
          true,
        )
        assert.equal(engine.submitPlan(card.planId, { summary: 'GUI draft submitted' }).ok, true)
        assert.equal(
          engine.notify(card.planId, {
            target: { kind: 'main' },
            kind: 'attention',
            text: 'GUI attention',
            needsPerson: true,
          }).ok,
          true,
        )
        assert.equal(
          engine.askUserQuestion!(card.planId, {
            questions: [{ id: 'q1', prompt: 'GUI question?' }],
          }).ok,
          true,
        )
      }
    }),
    executor: runner,
    roles: ROLES,
    projects: [],
    now: () => 1_700_000_000_000,
    timing: { evalWaitMs: 0, relayWaitMs: 0 },
  })

  hub.receive({ source: 'gui', id: 'trig-gui-plan', text: '/plan GUI Only' } as any)
  await hub.drain({ untilRunning: true })
  hub.receive({ source: 'gui', id: 'trig-gui-fwd', text: 'follow up from main' } as any)
  await hub.drain({ untilRunning: true })

  const snap = inspectDb(dbPath)
  assert.equal(snap.outbox.length, 0)
  assert.equal(guiSent.length, 0)
  const parsedConv = snap.conv.map((r) => JSON.parse(r.body) as Record<string, any>)
  const createReceipt = parsedConv.find(
    (e) => e.triggerId === 'trig-gui-plan' && e.speaker === 'router' && e.origin === 'system',
  )
  assert.ok(createReceipt, 'GUI createPlanSession must emit a compact forwarding receipt in main')
  assert.equal(createReceipt.uiLinks?.[0]?.kind, 'open_plan')
  const fwdReceipt = parsedConv.find(
    (e) => e.triggerId === 'trig-gui-fwd' && e.speaker === 'router' && e.origin === 'system',
  )
  assert.ok(fwdReceipt, 'GUI forwardToPlan must emit a compact forwarding receipt in main')
  assert.equal(fwdReceipt.uiLinks?.[0]?.kind, 'open_plan')

  await hub.close()
})

test('notePlanStatus preserves explicit pending_acceptance with unexpanded optional step while patchPlanStep rework returns to executing', async () => {
  const workRoot = mkdtempSync(join(tmpdir(), 'sa-pa-race-'))
  const dbPath = tempDbPath()
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'step done' }])
  const runner = new Runner({ agents: { 'w-coder': agent }, profiles: PROFILES, workRoot })

  const hub = openHub({
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: {
      bind() {},
      async route() {
        return []
      },
    },
    planSessions: new ScriptedPlanSessions((engine, card) => {
      if (card.kind === 'start_draft') {
        assert.equal(
          engine.updatePlan(card.planId, { bodyMarkdown: '# Spec', summary: 'Summary' }).ok,
          true,
        )
        assert.equal(
          engine.setPlanSteps(card.planId, {
            steps: [
              { stepKey: 's1', title: 'Primary', role: 'coder' },
              { stepKey: 's2', title: 'Optional follow-up', role: 'coder' },
            ],
          }).ok,
          true,
        )
        assert.equal(engine.submitPlan(card.planId, { summary: 'Ready for review' }).ok, true)
      }
    }),
    executor: runner,
    roles: ROLES,
    projects: [],
    now: () => 1_700_000_000_000,
    timing: { evalWaitMs: 0, relayWaitMs: 0 },
  })

  const created = hub.createPlan({
    title: 'Acceptance Race Guard',
    initiator: 'alice',
    summary: 'Initial',
    bodyMarkdown: '# Spec',
    steps: [
      { stepKey: 's1', title: 'Primary', role: 'coder' },
      { stepKey: 's2', title: 'Optional follow-up', role: 'coder' },
    ],
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id
  const exec = hub.executePlan(planId, {
    mode: 'auto',
    stepKeys: ['s1'],
    by: { login: 'alice', admin: true },
  })
  assert.equal(exec.ok, true)
  await hub.drain()

  const db = openStore(dbPath)
  const ctxLike: any = {
    db,
    now: () => 1_700_000_001_000,
    roles: ROLES,
    projects: [],
    settings: { placement: { dataClasses: { levels: [] }, classes: {} } },
    rules: [],
    policyVersion: 'test',
  }
  const comp = completePlanForAcceptance(ctxLike, planId, {
    completionSummary: 'Primary done; s2 optional',
  })
  assert.equal(comp.ok, true)
  assert.equal(computePlanStatusCode(ctxLike, planId), PLAN_STATUS_CODE.pending_acceptance)
  assert.equal(notePlanStatus(ctxLike, planId), 'pending_acceptance')
  assert.equal(hub.getPlan(planId)?.status, 'pending_acceptance')

  // Appending/patching a rework step during pending_acceptance explicitly returns the plan to executing.
  const patched = patchPlanStepInExecution(
    ctxLike,
    planId,
    's3_rework',
    { title: 'Rework step', role: 'coder', dependsOn: ['s1'] },
    'User requested rework',
    'plan_orchestrator',
  )
  assert.equal(patched.ok, true)
  assert.equal(hub.getPlan(planId)?.status, 'executing')

  db.close()
  await hub.close()
})
