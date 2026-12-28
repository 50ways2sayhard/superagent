// Phase 3 E2E acceptance test (injectable clock):
// - `schedule_wakeup` / `cancel_wakeup` delayed self-wakeup lifecycle.
// - 5-cycle anti-loop cap (`MAX_AUTO_WAKEUP_CHAIN = 5`) + reset on human message.
// - `propose_cron(targetPlan: true)` -> confirm writes cron job and wakes PlanSession ->
//   due slot delivers `cron` SessionNotice directly to PlanSession without creating a Ticket.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openHub } from '../../src/hub/hub.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  ScriptedPlanSessions,
  type PlanCardEvent,
  type PlanContextPayload,
  type PlanEngine,
} from '../../src/hub/orchestration/plans/plan-sessions.ts'
import { MAX_AUTO_WAKEUP_CHAIN } from '../../src/hub/services/wakeups.ts'
import {
  AcceptAllMainSession,
  defaultClientSources,
  ScriptedAgent,
  tempDbPath,
} from '../support/fakes.ts'

test('Phase 3 E2E: scheduled_wakeup cancel, 5-cycle anti-loop cap + human reset, and plan-targeted cron without creating Ticket', async (t) => {
  let nowMs = Date.parse('2026-12-22T08:00:00Z')
  const notices: Array<{ card: PlanCardEvent; sourceKind?: string; title?: string }> = []
  let engineRef: PlanEngine | undefined

  const ps = new ScriptedPlanSessions((engine, card) => {
    engineRef = engine
    if (card.kind === 'session_notice') {
      const rawCtx = engine.planContext(card.planId)
      const ctx: PlanContextPayload | null = 'error' in rawCtx ? null : rawCtx
      notices.push({
        card,
        sourceKind: ctx?.trigger?.sessionNotice?.sourceKind,
        title: ctx?.trigger?.sessionNotice?.title,
      })
    }
  })

  const dbPath = tempDbPath()
  const hub = openHub({
    clientSources: defaultClientSources(),
    sources: [],
    dbPath,
    allowlist: ['alice'],
    now: () => nowMs,
    mainSession: new AcceptAllMainSession(),
    planSessions: ps,
    executor: new Runner({ agent: new ScriptedAgent(() => []), workRoot: `${dbPath}.work` }),
  })
  t.after(() => hub.close())

  const created = hub.createPlan({
    title: 'Wakeup Plan',
    bodyMarkdown: 'Check MR908 periodically',
    status: 'pending_review',
    initiator: 'alice',
  })
  assert.equal(created.ok, true)
  if (!created.ok) return
  const planId = created.plan.id
  hub.sendPlanMessage(planId, { text: 'init', by: { login: 'alice', admin: false } })
  await hub.drain()
  assert.ok(engineRef)

  // 1. Schedule then cancel before due time -> does not fire.
  const w0 = engineRef.scheduleWakeup!(planId, {
    key: 'temp-check',
    about: 'Should be cancelled',
    afterSeconds: 60,
  })
  assert.equal(w0.ok, true)
  const cancelled = engineRef.cancelWakeup!(planId, { key: 'temp-check' })
  assert.equal(cancelled.ok, true)
  assert.equal(cancelled.ok && cancelled.cancelled, true)
  nowMs += 120_000
  await hub.drain()
  assert.equal(notices.length, 0)

  // 2. Auto-wakeup chain fires up to MAX_AUTO_WAKEUP_CHAIN (5), then blocks the 6th.
  for (let i = 1; i <= MAX_AUTO_WAKEUP_CHAIN; i++) {
    const s = engineRef.scheduleWakeup!(planId, {
      key: `loop-${i}`,
      about: `Check #${i}`,
      afterSeconds: 30,
    })
    assert.equal(s.ok, true, `wakeup #${i} should be allowed`)
    nowMs += 60_000
    await hub.drain()
  }
  assert.equal(
    notices.filter((n) => n.sourceKind === 'scheduled_wakeup').length,
    MAX_AUTO_WAKEUP_CHAIN,
  )
  const blocked = engineRef.scheduleWakeup!(planId, {
    key: 'loop-6',
    about: 'Should hit cap',
    afterSeconds: 30,
  })
  assert.equal(blocked.ok, false)

  // Human message resets the auto-wakeup chain counter.
  const msg = hub.sendPlanMessage(planId, {
    text: 'Continue checking please',
    by: { login: 'alice', admin: false },
  })
  assert.equal(msg.ok, true)
  await hub.drain()
  const afterReset = engineRef.scheduleWakeup!(planId, {
    key: 'after-reset',
    about: 'Allowed again',
    afterSeconds: 30,
  })
  assert.equal(afterReset.ok, true, JSON.stringify(afterReset))
  nowMs += 60_000
  await hub.drain()
  assert.equal(
    notices.filter((n) => n.sourceKind === 'scheduled_wakeup').length,
    MAX_AUTO_WAKEUP_CHAIN + 1,
  )

  // 3. Plan-targeted cron proposal -> confirm writes cron job and wakes PlanSession ->
  //    due slot delivers `cron` SessionNotice directly to PlanSession without creating a Ticket.
  const proposed = engineRef.proposeCron!(planId, {
    job: 'mr908-cron',
    prompt: 'Check if MR908 merged',
    everyMs: 60_000,
    targetPlan: true,
    reason: 'Recurring status check',
  })
  assert.equal(proposed.ok, true, JSON.stringify(proposed))
  if (!proposed.ok) return

  const confirmed = await hub.confirmProposal(proposed.proposalId, { login: 'alice', admin: true })
  assert.equal(confirmed.ok, true, JSON.stringify(confirmed))
  await hub.drain()
  assert.ok(
    notices.some((n) => n.sourceKind === 'proposal_confirmed' && n.title?.includes('mr908-cron')),
  )

  const jobs = hub.cronJobs()
  const savedJob = jobs.find((j) => j.job === 'mr908-cron')
  assert.ok(savedJob)
  assert.deepEqual(savedJob.target, { kind: 'plan', planId })

  const ticketsBefore = hub.tickets().length
  nowMs += 120_000
  await hub.drain()
  assert.ok(
    notices.some((n) => n.sourceKind === 'cron'),
    `expected cron SessionNotice in PlanSession, got: ${JSON.stringify(notices.map((n) => n.sourceKind))}`,
  )
  assert.equal(hub.tickets().length, ticketsBefore, 'plan-targeted cron must not create a Ticket')
})
