// Regression tests for fail-closed ownership checks in POST /api/v1/watches/cancel (`cancelWatchFn`).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { openStore } from '../../src/hub/store/db.ts'
import { insertPlan } from '../../src/hub/repos/plans.ts'
import { insertTicket } from '../../src/hub/repos/tickets.ts'
import {
  getExternalWatchById,
  insertExternalWatch,
  type ExternalWatchRecord,
} from '../../src/hub/repos/watches.ts'
import {
  getScheduledWakeupById,
  insertScheduledWakeup,
  type ScheduledWakeupRecord,
} from '../../src/hub/repos/wakeups.ts'
import { clientHub } from '../support/client-hub.ts'

function makeWatch(
  overrides: Partial<ExternalWatchRecord> &
    Pick<ExternalWatchRecord, 'id' | 'ownerKind' | 'ownerId' | 'target'>,
): ExternalWatchRecord {
  return {
    integrationId: 'test-mcp',
    mode: 'mcp_poll',
    label: `watch ${overrides.id}`,
    spec: { tool: 'status', arguments: {}, condition: 'changed' },
    triggerMode: 'once',
    status: 'active',
    intervalSec: 60,
    nextPollAt: Date.now() + 60_000,
    createdBy: overrides.ownerId,
    createdAt: Date.now(),
    ...overrides,
  }
}

function makeWakeup(
  overrides: Partial<Omit<ScheduledWakeupRecord, 'firedAt'>> &
    Pick<ScheduledWakeupRecord, 'id' | 'ownerKind' | 'ownerId'>,
): Omit<ScheduledWakeupRecord, 'firedAt'> {
  return {
    wakeKey: `key_${overrides.id}`,
    about: `wakeup ${overrides.id}`,
    wakeAt: Date.now() + 60_000,
    status: 'pending',
    autoChainCount: 1,
    createdAt: Date.now(),
    ...overrides,
  }
}

test('POST /api/v1/watches/cancel enforces fail-closed ownership across all watch and wakeup kinds', async (t) => {
  const h = await clientHub(t)
  const adminToken = h.tokens.alice // admin user ('alice')
  const bobToken = h.tokens.bob // non-admin user ('bob')
  const carolToken = h.hub.users.add('carol') // non-admin resource owner ('carol')

  const db = openStore(h.dbPath)
  t.after(() => db.close())

  const now = Date.now()
  const carolPlanId = insertPlan(db, {
    sessionId: 'plan-sess-carol',
    slug: 'carol-plan',
    title: 'Carol Plan',
    summary: 'summary',
    bodyMarkdown: '# plan',
    status: 1,
    projectId: null,
    projectName: null,
    authorRole: null,
    orchestratorRoleId: null,
    orchestratorRole: null,
    planningTicketId: null,
    initiator: 'carol',
    syncToProjectFile: false,
    createdAt: now,
    updatedAt: now,
  })
  const orphanInitiatorPlanId = insertPlan(db, {
    sessionId: 'plan-sess-empty-init',
    slug: 'empty-init-plan',
    title: 'Empty Initiator Plan',
    summary: 'summary',
    bodyMarkdown: '# plan',
    status: 1,
    projectId: null,
    projectName: null,
    authorRole: null,
    orchestratorRoleId: null,
    orchestratorRole: null,
    planningTicketId: null,
    initiator: '',
    syncToProjectFile: false,
    createdAt: now,
    updatedAt: now,
  })

  const carolTicketId = 'T-carol-1'
  insertTicket(db, {
    id: carolTicketId,
    shortName: 'carol-1',
    mandate: { goal: 'carol task' },
    channel: { source: 'gui', key: 'gui:carol' },
    placement: { initiator: 'carol' } as never,
    createdAt: now,
  })
  const noInitTicketId = 'T-no-init-1'
  insertTicket(db, {
    id: noInitTicketId,
    shortName: 'no-init-1',
    mandate: { goal: 'orphan task' },
    channel: { source: 'gui', key: 'gui:orphan' },
    placement: {} as never,
    createdAt: now,
  })

  // Seed watches and wakeups covering all owner kinds, targets, and orphan/status edge cases.
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_marker_ticket_1',
      ownerKind: 'ticket',
      ownerId: carolTicketId,
      target: { kind: 'ticket', ticketId: carolTicketId },
      createdBy: 'carol',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_marker_plan_1',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      target: { kind: 'plan', planId: carolPlanId },
      createdBy: 'carol',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_marker_user_1',
      ownerKind: 'user',
      ownerId: 'alice',
      target: { kind: 'main' },
      createdBy: 'alice',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_bob_main_user',
      ownerKind: 'user',
      ownerId: 'bob',
      target: { kind: 'main' },
      createdBy: 'bob',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_carol_user_nonmain',
      ownerKind: 'user',
      ownerId: 'carol',
      target: { kind: 'ticket', ticketId: carolTicketId },
      createdBy: 'carol',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_orphan_plan_missing',
      ownerKind: 'plan',
      ownerId: '999999',
      target: { kind: 'plan', planId: 999999 },
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_orphan_plan_empty_init',
      ownerKind: 'plan',
      ownerId: String(orphanInitiatorPlanId),
      target: { kind: 'plan', planId: orphanInitiatorPlanId },
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_orphan_ticket_missing',
      ownerKind: 'ticket',
      ownerId: 'T-does-not-exist',
      target: { kind: 'ticket', ticketId: 'T-does-not-exist' },
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_orphan_ticket_no_init',
      ownerKind: 'ticket',
      ownerId: noInitTicketId,
      target: { kind: 'ticket', ticketId: noInitTicketId },
    }),
  )

  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wkp_marker_plan_1',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wkp_marker_ticket_1',
      ownerKind: 'ticket',
      ownerId: carolTicketId,
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wkp_carol_plan_fired',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      status: 'fired',
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wkp_orphan_plan_missing',
      ownerKind: 'plan',
      ownerId: '999999',
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wkp_orphan_ticket_no_init',
      ownerKind: 'ticket',
      ownerId: noInitTicketId,
    }),
  )

  // 1. Non-admin 'bob' must receive 403 forbidden for every watch/wakeup he does not own
  //    (including main-target watches, orphaned records, and non-pending wakeups of other users).
  const bobForbiddenCases: Array<{ kind: 'watch' | 'wakeup'; id: string; expectedStatus: string }> =
    [
      { kind: 'watch', id: 'wch_marker_ticket_1', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_marker_plan_1', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_marker_user_1', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_bob_main_user', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_carol_user_nonmain', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_orphan_plan_missing', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_orphan_plan_empty_init', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_orphan_ticket_missing', expectedStatus: 'active' },
      { kind: 'watch', id: 'wch_orphan_ticket_no_init', expectedStatus: 'active' },
      { kind: 'wakeup', id: 'wkp_marker_plan_1', expectedStatus: 'pending' },
      { kind: 'wakeup', id: 'wkp_marker_ticket_1', expectedStatus: 'pending' },
      { kind: 'wakeup', id: 'wkp_carol_plan_fired', expectedStatus: 'fired' },
      { kind: 'wakeup', id: 'wkp_orphan_plan_missing', expectedStatus: 'pending' },
      { kind: 'wakeup', id: 'wkp_orphan_ticket_no_init', expectedStatus: 'pending' },
    ]

  for (const c of bobForbiddenCases) {
    const res = await h.call('/api/v1/watches/cancel', { kind: c.kind, id: c.id }, bobToken)
    assert.equal(res.status, 403, `expected 403 for bob cancelling ${c.kind} ${c.id}`)
    assert.deepEqual(res.body, { error: 'forbidden' })
    if (c.kind === 'watch') {
      assert.equal(getExternalWatchById(db, c.id)?.status, c.expectedStatus)
    } else {
      assert.equal(getScheduledWakeupById(db, c.id)?.status, c.expectedStatus)
    }
  }

  // 2. Non-admin owner 'carol' succeeds for her own watches and wakeups, and gets 404 for her own fired wakeup.
  for (const c of [
    { kind: 'watch' as const, id: 'wch_marker_ticket_1' },
    { kind: 'watch' as const, id: 'wch_marker_plan_1' },
    { kind: 'watch' as const, id: 'wch_carol_user_nonmain' },
    { kind: 'wakeup' as const, id: 'wkp_marker_plan_1' },
    { kind: 'wakeup' as const, id: 'wkp_marker_ticket_1' },
  ]) {
    const res = await h.call('/api/v1/watches/cancel', c, carolToken)
    assert.equal(res.status, 200, `expected 200 for carol cancelling own ${c.kind} ${c.id}`)
    assert.deepEqual(res.body, { ok: true, cancelled: true })
    if (c.kind === 'watch') {
      assert.equal(getExternalWatchById(db, c.id)?.status, 'cancelled')
    } else {
      assert.equal(getScheduledWakeupById(db, c.id)?.status, 'cancelled')
    }
  }

  const carolFired = await h.call(
    '/api/v1/watches/cancel',
    { kind: 'wakeup', id: 'wkp_carol_plan_fired' },
    carolToken,
  )
  assert.equal(carolFired.status, 404)

  const missingWatch = await h.call(
    '/api/v1/watches/cancel',
    { kind: 'watch', id: 'wch_nonexistent' },
    bobToken,
  )
  assert.equal(missingWatch.status, 404)

  const missingWakeup = await h.call(
    '/api/v1/watches/cancel',
    { kind: 'wakeup', id: 'wkp_nonexistent' },
    bobToken,
  )
  assert.equal(missingWakeup.status, 404)

  // 3. Admin ('alice') succeeds for main/user watches and orphaned watches/wakeups.
  for (const c of [
    { kind: 'watch' as const, id: 'wch_marker_user_1' },
    { kind: 'watch' as const, id: 'wch_bob_main_user' },
    { kind: 'watch' as const, id: 'wch_orphan_plan_missing' },
    { kind: 'watch' as const, id: 'wch_orphan_ticket_no_init' },
    { kind: 'wakeup' as const, id: 'wkp_orphan_plan_missing' },
    { kind: 'wakeup' as const, id: 'wkp_orphan_ticket_no_init' },
  ]) {
    const res = await h.call('/api/v1/watches/cancel', c, adminToken)
    assert.equal(res.status, 200, `expected 200 for admin cancelling ${c.kind} ${c.id}`)
    assert.deepEqual(res.body, { ok: true, cancelled: true })
    if (c.kind === 'watch') {
      assert.equal(getExternalWatchById(db, c.id)?.status, 'cancelled')
    } else {
      assert.equal(getScheduledWakeupById(db, c.id)?.status, 'cancelled')
    }
  }
})

test('listWatchesFn and POST /api/v1/watches return server-evaluated canCancel capability flags', async (t) => {
  const h = await clientHub(t)
  const adminToken = h.tokens.alice
  const bobToken = h.tokens.bob
  const carolToken = h.hub.users.add('carol')
  const debugToken = h.hub.users.add('diag', { scope: 'readonly_debug' })

  const db = openStore(h.dbPath)
  t.after(() => db.close())

  const now = Date.now()
  const carolPlanId = insertPlan(db, {
    sessionId: 'plan-sess-carol-cap',
    slug: 'carol-cap-plan',
    title: 'Carol Cap Plan',
    summary: 'summary',
    bodyMarkdown: '# plan',
    status: 1,
    projectId: null,
    projectName: null,
    authorRole: null,
    orchestratorRoleId: null,
    orchestratorRole: null,
    planningTicketId: null,
    initiator: 'carol',
    syncToProjectFile: false,
    createdAt: now,
    updatedAt: now,
  })
  const carolTicketId = 'T-carol-cap-1'
  insertTicket(db, {
    id: carolTicketId,
    shortName: 'carol-cap-1',
    mandate: { goal: 'carol cap task' },
    channel: { source: 'gui', key: 'gui:carol' },
    placement: { initiator: 'carol' } as never,
    createdAt: now,
  })

  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_cap_carol_plan',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      target: { kind: 'plan', planId: carolPlanId },
      createdBy: 'carol',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_cap_carol_ticket',
      ownerKind: 'ticket',
      ownerId: carolTicketId,
      target: { kind: 'ticket', ticketId: carolTicketId },
      createdBy: 'carol',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_cap_carol_user_nonmain',
      ownerKind: 'user',
      ownerId: 'carol',
      target: { kind: 'ticket', ticketId: carolTicketId },
      createdBy: 'carol',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_cap_carol_plan_main',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
      target: { kind: 'main' },
      createdBy: 'carol',
    }),
  )
  insertExternalWatch(
    db,
    makeWatch({
      id: 'wch_cap_admin_main',
      ownerKind: 'user',
      ownerId: 'alice',
      target: { kind: 'main' },
      createdBy: 'alice',
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wkp_cap_carol_plan',
      ownerKind: 'plan',
      ownerId: String(carolPlanId),
    }),
  )
  insertScheduledWakeup(
    db,
    makeWakeup({
      id: 'wkp_cap_carol_ticket',
      ownerKind: 'ticket',
      ownerId: carolTicketId,
    }),
  )

  // 1. Admin receives canCancel: true on all watches (including main-target) and wakeups.
  const adminRes = await h.call('/api/v1/watches', {}, adminToken)
  assert.equal(adminRes.status, 200)
  assert.equal(adminRes.body.watches.length, 5)
  assert.equal(adminRes.body.wakeups.length, 2)
  for (const w of adminRes.body.watches as Array<{ id: string; canCancel: boolean }>) {
    assert.equal(w.canCancel, true, `expected admin canCancel=true for watch ${w.id}`)
  }
  for (const wu of adminRes.body.wakeups as Array<{ id: string; canCancel: boolean }>) {
    assert.equal(wu.canCancel, true, `expected admin canCancel=true for wakeup ${wu.id}`)
  }

  // 2. Verified owner 'carol' receives canCancel: true on her non-main watches and wakeups,
  //    and canCancel: false on her plan-owned main-target watch (if visible via planId or direct listWatches).
  const carolRes = await h.call('/api/v1/watches', {}, carolToken)
  assert.equal(carolRes.status, 200)
  const carolWatches = new Map(
    (carolRes.body.watches as Array<{ id: string; canCancel: boolean }>).map((w) => [
      w.id,
      w.canCancel,
    ]),
  )
  assert.equal(carolWatches.get('wch_cap_carol_plan'), true)
  assert.equal(carolWatches.get('wch_cap_carol_ticket'), true)
  assert.equal(carolWatches.get('wch_cap_carol_user_nonmain'), true)
  for (const wu of carolRes.body.wakeups as Array<{ id: string; canCancel: boolean }>) {
    assert.equal(wu.canCancel, true, `expected owner canCancel=true for wakeup ${wu.id}`)
  }

  // Plan-scoped query for carol includes her plan's main-target watch, which must have canCancel: false.
  const carolPlanRes = await h.call('/api/v1/watches', { planId: carolPlanId }, carolToken)
  assert.equal(carolPlanRes.status, 200)
  const carolPlanWatches = new Map(
    (carolPlanRes.body.watches as Array<{ id: string; canCancel: boolean }>).map((w) => [
      w.id,
      w.canCancel,
    ]),
  )
  assert.equal(carolPlanWatches.get('wch_cap_carol_plan'), true)
  if (carolPlanWatches.has('wch_cap_carol_plan_main')) {
    assert.equal(carolPlanWatches.get('wch_cap_carol_plan_main'), false)
  }

  // Direct listWatches call for carol with plan-owned main-target watch also verifies canCancel: false.
  const directCarol = h.hub.listWatches({
    planId: carolPlanId,
    by: { login: 'carol', admin: false, scope: 'full' },
  })
  for (const w of directCarol.watches) {
    assert.equal(
      w.canCancel,
      w.target.kind !== 'main',
      `expected canCancel=${w.target.kind !== 'main'} for carol watch ${w.id}`,
    )
  }

  // 3. readonly_debug caller sees all watches and wakeups, with canCancel: false on every item,
  //    and cancelWatch rejects readonly_debug with 403.
  const debugRes = await h.call('/api/v1/watches', {}, debugToken)
  assert.equal(debugRes.status, 200)
  assert.equal(debugRes.body.watches.length, 5)
  assert.equal(debugRes.body.wakeups.length, 2)
  for (const w of debugRes.body.watches as Array<{ id: string; canCancel: boolean }>) {
    assert.equal(w.canCancel, false, `expected readonly_debug canCancel=false for watch ${w.id}`)
  }
  for (const wu of debugRes.body.wakeups as Array<{ id: string; canCancel: boolean }>) {
    assert.equal(wu.canCancel, false, `expected readonly_debug canCancel=false for wakeup ${wu.id}`)
  }
  const directDebugCancel = h.hub.cancelWatch('watch', 'wch_cap_carol_plan', {
    login: 'carol',
    admin: false,
    scope: 'readonly_debug',
  })
  assert.equal(directDebugCancel.ok, false)
  if (!directDebugCancel.ok) assert.equal(directDebugCancel.status, 403)

  // 4. Non-owner 'bob' sees none of carol's watches/wakeups, and omitted caller fails closed to canCancel: false.
  const bobRes = await h.call('/api/v1/watches', {}, bobToken)
  assert.equal(bobRes.status, 200)
  assert.equal(bobRes.body.watches.length, 0)
  assert.equal(bobRes.body.wakeups.length, 0)

  const anonDirect = h.hub.listWatches({})
  assert.equal(anonDirect.watches.length, 5)
  for (const w of anonDirect.watches) {
    assert.equal(w.canCancel, false, `expected omitted caller canCancel=false for watch ${w.id}`)
  }
  for (const wu of anonDirect.wakeups) {
    assert.equal(wu.canCancel, false, `expected omitted caller canCancel=false for wakeup ${wu.id}`)
  }
})
