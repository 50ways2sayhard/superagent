// Tests for P6: deleted memory forgetting tombstones (blocking automated agent writes & promotion
// proposals while allowing explicit human resurrection), persistent promotion dismissal
// (`promotion_dismissed_at`), idle 30m pure 0-token structural lint (no regex/question capture),
// note deduplication & stale short-memory archiving, daily cap & busy skip, and exponential failure
// backoff with graceful degradation.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DEFAULT_TIMING } from '../../src/config/defaults.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { appendConversation } from '../../src/hub/store/conversation.ts'
import {
  deleteMemory,
  dismissMemoryPromotion,
  promoteMemory,
  proposeMemoryPromotion,
  saveMemory,
} from '../../src/hub/services/memory.ts'
import {
  CONSOLIDATION_BASE_BACKOFF_MS,
  MEMORY_CONSOLIDATION_STATE_KEY,
  maybeRunIdleMemoryConsolidation,
  runMemoryConsolidation,
  type MemoryConsolidationState,
} from '../../src/hub/services/memory-consolidation.ts'
import { getStateJson } from '../../src/hub/repos/kv.ts'
import { getMemoryById, listMemoryRecords } from '../../src/hub/repos/memory.ts'
import { tempDbPath } from '../support/fakes.ts'

test('P6: deleted memory acts as a forgetting tombstone against agent writes and promotion proposals while allowing human resurrection', () => {
  const db = openStore(tempDbPath())
  let now = 1_700_000_000_000
  const c = { db, now: () => (now += 1_000) }
  try {
    const saved = saveMemory(c, {
      horizon: 'long',
      scopeKind: 'global',
      trust: 'confirmed',
      key: 'git.push_policy',
      abstract: 'never push without asking',
      sourceKind: 'human',
      createdBy: 'alice',
    })
    assert.equal(saved.ok, true)
    if (!saved.ok) return

    const del = deleteMemory(c, saved.memory.id, 'alice')
    assert.equal(del.ok, true)

    // Automated agent note write is blocked by tombstone.
    const blockedAgent = saveMemory(c, {
      horizon: 'long',
      scopeKind: 'global',
      trust: 'note',
      key: 'git.push_policy',
      abstract: 'agent re-learned push policy',
      sourceKind: 'agent',
      createdBy: 'coder',
    })
    assert.equal(blockedAgent.ok, false)
    if (!blockedAgent.ok) assert.equal(blockedAgent.status, 409)

    // Promotion proposal targeting the forgotten key is also blocked.
    const planNote = saveMemory(c, {
      horizon: 'short',
      scopeKind: 'plan',
      scopeId: '1',
      trust: 'note',
      key: 'git.push_policy',
      abstract: 're-learned in plan 1',
      sourceKind: 'agent',
      createdBy: 'plan:1',
    })
    assert.equal(planNote.ok, true)
    if (!planNote.ok) return
    const blockedPromote = proposeMemoryPromotion(c, {
      sourceMemoryId: planNote.memory.id,
      planId: 1,
      targetScopeKind: 'global',
      key: 'git.push_policy',
      abstract: 'promote forgotten rule',
      by: 'plan:1',
    })
    assert.equal(blockedPromote.ok, false)
    if (!blockedPromote.ok) assert.equal(blockedPromote.status, 409)

    const tombstoneLogs = db
      .prepare("SELECT kind FROM journal WHERE kind = 'memory.tombstone_blocked'")
      .all()
    assert.equal(tombstoneLogs.length, 2)

    // Explicit human confirmed write resurrects the key cleanly.
    const resurrected = saveMemory(c, {
      horizon: 'long',
      scopeKind: 'global',
      trust: 'confirmed',
      key: 'git.push_policy',
      abstract: 'ask before pushing to origin',
      sourceKind: 'human',
      createdBy: 'alice',
    })
    assert.equal(resurrected.ok, true)

    // Subsequent agent note no longer sees an active tombstone.
    const afterResurrect = proposeMemoryPromotion(c, {
      sourceMemoryId: planNote.memory.id,
      planId: 1,
      targetScopeKind: 'global',
      key: 'git.push_policy',
      abstract: 'updated suggestion',
      by: 'plan:1',
    })
    assert.equal(afterResurrect.ok, true)
  } finally {
    db.close()
  }
})

test('P6: idle gate, busy skip, and max-once-per-day cap gate self-consolidation cleanly', () => {
  const db = openStore(tempDbPath())
  let now = Date.parse('2026-12-25T10:00:00Z')
  let busy = false
  const c = {
    db,
    now: () => now,
    timing: { ...DEFAULT_TIMING, memoryConsolidationIdleMs: 30 * 60_000 },
    mainSession: { isBusy: () => busy, route: async () => [] },
  }
  try {
    // No conversation yet -> not_idle.
    assert.equal(maybeRunIdleMemoryConsolidation(c).skippedReason, 'not_idle')

    appendConversation(db, () => now, { speaker: 'person', author: 'alice', text: 'hello world' })
    // Too soon (10m < 30m).
    now += 10 * 60_000
    assert.equal(maybeRunIdleMemoryConsolidation(c).skippedReason, 'not_idle')

    // Idle enough, but session is busy.
    now += 25 * 60_000
    busy = true
    assert.equal(maybeRunIdleMemoryConsolidation(c).skippedReason, 'session_busy')

    // Idle & free -> runs once today.
    busy = false
    const first = maybeRunIdleMemoryConsolidation(c)
    assert.equal(first.ran, true)
    assert.equal(maybeRunIdleMemoryConsolidation(c).skippedReason, 'already_ran_today')

    // Next UTC day + idle -> eligible again.
    now = Date.parse('2026-12-26T10:00:00Z')
    const second = maybeRunIdleMemoryConsolidation(c)
    assert.equal(second.ran, true)
  } finally {
    db.close()
  }
})

test('P6: idle consolidation is pure language-agnostic lint — emits zero proposals and merges/archives notes', () => {
  const db = openStore(tempDbPath())
  const baseTime = Date.parse('2026-12-25T10:00:00Z')
  let now = baseTime
  const c = {
    db,
    now: () => now,
    timing: { ...DEFAULT_TIMING, memoryShortStaleMs: 14 * 24 * 60 * 60_000 },
  }
  try {
    // Human utterances (Chinese & English) and Plan Q&A short memories must NEVER become proposals.
    appendConversation(db, () => baseTime, {
      speaker: 'person',
      author: 'alice',
      text: '默认不要自动 push，必须等我确认',
    })
    appendConversation(db, () => baseTime + 1_000, {
      speaker: 'person',
      author: 'alice',
      text: '记住：部署前先跑 smoke test',
    })
    appendConversation(db, () => baseTime + 2_000, {
      speaker: 'person',
      author: 'alice',
      text: 'Never push without explicit approval from me',
    })
    appendConversation(db, () => baseTime + 3_000, {
      speaker: 'router',
      author: 'router',
      text: '记住：这条来自助手的话绝不能被抽取为偏好',
    })
    const planQaMem = saveMemory(c, {
      horizon: 'short',
      scopeKind: 'plan',
      scopeId: '18',
      trust: 'confirmed',
      key: 'plan.q_next_q-ee1eb49b',
      abstract: '先把排查的结论告诉我，是什么原因导致如此大量的hang',
      sourceKind: 'question',
      sourceRef: 'Q-ee1eb49b',
      createdBy: 'alice',
    })
    assert.ok(planQaMem.ok)
    const humanShortMem = saveMemory(c, {
      horizon: 'short',
      scopeKind: 'plan',
      scopeId: '18',
      trust: 'confirmed',
      key: 'git.push_policy',
      abstract: '先不 push，本地 A1 暂挂',
      sourceKind: 'human',
      sourceRef: 'Q-742e8cae',
      createdBy: 'alice',
    })
    assert.ok(humanShortMem.ok)

    // Confirmed memory + duplicate note -> note gets superseded.
    saveMemory(c, {
      horizon: 'long',
      scopeKind: 'global',
      trust: 'confirmed',
      key: 'git.commit_style',
      abstract: 'use conventional commits',
      sourceKind: 'human',
      createdBy: 'alice',
    })
    const projRedundant = saveMemory(c, {
      horizon: 'long',
      scopeKind: 'project',
      scopeId: 'app',
      trust: 'note',
      key: 'git.commit_style',
      abstract: 'Use conventional commits.',
      sourceKind: 'agent',
      createdBy: 'coder',
    })
    assert.ok(projRedundant.ok)

    // Two duplicate same-scope notes with distinct content -> merged into newest.
    const olderDup = saveMemory(c, {
      horizon: 'long',
      scopeKind: 'project',
      scopeId: 'app',
      trust: 'note',
      key: 'repo.note_a',
      abstract: 'run lint before tests',
      content: 'older extra detail',
      sourceKind: 'agent',
      createdBy: 'coder',
    })
    now += 5_000
    const newerDup = saveMemory(c, {
      horizon: 'long',
      scopeKind: 'project',
      scopeId: 'app',
      trust: 'note',
      key: 'repo.note_b',
      abstract: 'Run lint before tests!',
      content: 'newer detail',
      sourceKind: 'agent',
      createdBy: 'coder',
    })
    assert.ok(olderDup.ok && newerDup.ok)

    // Expired & stale short memories -> archived.
    const expiredMem = saveMemory(c, {
      horizon: 'short',
      scopeKind: 'project',
      scopeId: 'app',
      trust: 'note',
      key: 'plan.exp_1',
      abstract: 'temporary note',
      sourceKind: 'agent',
      createdBy: 'plan:1',
      expiresAt: baseTime + 1_000,
    })
    const staleShort = saveMemory(c, {
      horizon: 'short',
      scopeKind: 'project',
      scopeId: 'app',
      trust: 'note',
      key: 'plan.stale_1',
      abstract: 'very old short note',
      sourceKind: 'agent',
      createdBy: 'plan:1',
    })
    assert.ok(expiredMem.ok && staleShort.ok)
    // Backdate staleShort updated_at by 20 days.
    db.prepare('UPDATE memory SET updated_at = ? WHERE id = ?').run(
      baseTime - 20 * 24 * 60 * 60_000,
      staleShort.memory.id,
    )

    now = baseTime + 40 * 60_000
    const res = runMemoryConsolidation(c)
    assert.equal(res.archivedShort, 2)
    assert.equal(res.mergedNotes, 2)

    // Zero pending proposals created from conversation text or Plan Q&A short memories.
    const pending = listMemoryRecords(db, { pendingPromotionOnly: true })
    assert.equal(pending.length, 0)

    // Redundant note & older duplicate superseded; keeper carries merged content.
    assert.equal(getMemoryById(db, projRedundant.memory.id)?.status, 'superseded')
    assert.equal(getMemoryById(db, olderDup.memory.id)?.status, 'superseded')
    const kept = getMemoryById(db, newerDup.memory.id)
    assert.equal(kept?.status, 'active')
    assert.ok(
      kept?.content?.includes('newer detail') && kept?.content?.includes('older extra detail'),
    )

    // Expired & stale short memories archived; fresh Plan Q&A short memories untouched.
    assert.equal(getMemoryById(db, expiredMem.memory.id)?.status, 'archived')
    assert.equal(getMemoryById(db, staleShort.memory.id)?.status, 'archived')
    assert.equal(getMemoryById(db, planQaMem.memory.id)?.status, 'active')
    assert.equal(getMemoryById(db, humanShortMem.memory.id)?.status, 'active')
  } finally {
    db.close()
  }
})

test('P6: dismissMemoryPromotion persists promotion_dismissed_at, blocks re-proposal, keeps manual promote working, and deletes legacy consolidation notes', () => {
  const db = openStore(tempDbPath())
  let now = Date.parse('2026-12-29T10:00:00Z')
  const c = { db, now: () => (now += 1_000) }
  try {
    const planNote = saveMemory(c, {
      horizon: 'short',
      scopeKind: 'plan',
      scopeId: '20',
      trust: 'note',
      key: 'workflow.ci_wait',
      abstract: 'Use schedule_wakeup instead of sleep polling',
      sourceKind: 'agent',
      createdBy: 'FtcOrchestrator',
    })
    assert.ok(planNote.ok)

    const proposed = proposeMemoryPromotion(c, {
      sourceMemoryId: planNote.memory.id,
      planId: 20,
      targetScopeKind: 'role',
      targetScopeId: 'FtcOrchestrator',
      key: 'workflow.ci_wait',
      abstract: 'Use schedule_wakeup instead of sleep polling',
      reason: 'Reusable CI wait workflow',
      by: 'FtcOrchestrator',
    })
    assert.ok(proposed.ok)

    const dismissed = dismissMemoryPromotion(c, planNote.memory.id, 'alice')
    assert.ok(dismissed.ok)
    assert.equal(dismissed.memory.promotionProposal, undefined)
    assert.ok(typeof dismissed.memory.promotionDismissedAt === 'number')
    assert.equal(dismissed.memory.status, 'active')

    // Re-proposing on the same sourceMemoryId is blocked with 409.
    const reproposeById = proposeMemoryPromotion(c, {
      sourceMemoryId: planNote.memory.id,
      planId: 20,
      targetScopeKind: 'role',
      targetScopeId: 'FtcOrchestrator',
      key: 'workflow.ci_wait',
      abstract: 'Retry proposal',
      by: 'FtcOrchestrator',
    })
    assert.equal(reproposeById.ok, false)
    if (!reproposeById.ok) {
      assert.equal(reproposeById.status, 409)
      assert.match(reproposeById.error, /already dismissed/)
    }

    // Re-proposing via planId + same key (resolving the dismissed source row) is also blocked.
    const reproposeByKey = proposeMemoryPromotion(c, {
      planId: 20,
      targetScopeKind: 'role',
      targetScopeId: 'FtcOrchestrator',
      key: 'workflow.ci_wait',
      abstract: 'Retry proposal by key',
      by: 'FtcOrchestrator',
    })
    assert.equal(reproposeByKey.ok, false)
    if (!reproposeByKey.ok) {
      assert.equal(reproposeByKey.status, 409)
      assert.match(reproposeByKey.error, /already dismissed/)
    }

    // Explicit human promotion still succeeds.
    const promoted = promoteMemory(
      c,
      planNote.memory.id,
      { scopeKind: 'role', scopeId: 'FtcOrchestrator' },
      'alice',
    )
    assert.ok(promoted.ok)
    assert.equal(promoted.promoted.trust, 'confirmed')
    assert.equal(promoted.source.status, 'promoted')

    // Dismissing a legacy consolidation staging note deletes it so it does not stay active.
    const legacyStaging = saveMemory(c, {
      horizon: 'short',
      scopeKind: 'global',
      scopeId: '',
      trust: 'note',
      key: 'git.push_policy',
      abstract: 'old regex capture',
      sourceKind: 'human',
      sourceRef: 'conversation:123',
      createdBy: 'consolidation',
    })
    assert.ok(legacyStaging.ok)
    const legacyProp = proposeMemoryPromotion(c, {
      sourceMemoryId: legacyStaging.memory.id,
      targetScopeKind: 'global',
      targetScopeId: '',
      key: 'git.push_policy',
      abstract: 'old regex capture',
      reason: 'idle consolidation (conversation:123)',
      by: 'consolidation',
    })
    assert.ok(legacyProp.ok)
    const dismissedLegacy = dismissMemoryPromotion(c, legacyStaging.memory.id, 'alice')
    assert.ok(dismissedLegacy.ok)
    assert.equal(dismissedLegacy.memory.status, 'deleted')
    assert.ok(typeof dismissedLegacy.memory.promotionDismissedAt === 'number')
  } finally {
    db.close()
  }
})

test('P6: consolidation failures trigger exponential backoff without throwing', () => {
  const db = openStore(tempDbPath())
  let now = Date.parse('2026-12-25T10:00:00Z')
  appendConversation(db, () => now, { speaker: 'person', author: 'alice', text: 'hi' })
  now += 40 * 60_000
  const c = {
    db,
    now: () => now,
    timing: { ...DEFAULT_TIMING, memoryConsolidationIdleMs: 30 * 60_000 },
    mainSession: { route: async () => [] },
  }
  const boom = () => {
    throw new Error('simulated consolidation failure')
  }
  try {
    const r1 = maybeRunIdleMemoryConsolidation(c, { runImpl: boom })
    assert.equal(r1.ran, false)
    assert.match(r1.error ?? '', /simulated consolidation failure/)
    const s1 = getStateJson<MemoryConsolidationState>(db, MEMORY_CONSOLIDATION_STATE_KEY)!
    assert.equal(s1.consecutiveFailures, 1)
    assert.equal(s1.backoffUntil, now + CONSOLIDATION_BASE_BACKOFF_MS)

    // Within backoff window -> skipped cleanly.
    now += 5 * 60_000
    assert.equal(maybeRunIdleMemoryConsolidation(c, { runImpl: boom }).skippedReason, 'backoff')

    // After first backoff expires -> second failure doubles backoff to 30m.
    now = s1.backoffUntil!
    maybeRunIdleMemoryConsolidation(c, { runImpl: boom })
    const s2 = getStateJson<MemoryConsolidationState>(db, MEMORY_CONSOLIDATION_STATE_KEY)!
    assert.equal(s2.consecutiveFailures, 2)
    assert.equal(s2.backoffUntil, now + CONSOLIDATION_BASE_BACKOFF_MS * 2)
  } finally {
    db.close()
  }
})
