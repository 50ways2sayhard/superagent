// Idle-period memory self-consolidation (`capture -> lint`) with lock-free re-entry guard,
// daily rate cap, high-trust human-only extraction, tombstone respect, note deduplication,
// stale short-memory archiving, and exponential failure backoff with graceful degradation.
import {
  getLatestConversationAt,
  listRecentHumanConversationEntries,
} from '../repos/conversations.ts'
import { getStateJson, setStateJson } from '../repos/kv.ts'
import {
  findActiveMemoryByScopeKey,
  findEffectiveDeletedTombstone,
  hasPendingPromotionForTargetKey,
  listActiveConfirmedMemories,
  listActiveNoteMemories,
  listExpiredOrStaleShortMemories,
  listHumanSourcedShortMemoriesWithoutProposal,
  markMemoryStatus,
  updateMemoryRow,
  type MemoryScopeKind,
} from '../repos/memory.ts'
import { tx, type Db } from '../store/db.ts'
import { journal } from '../store/journal.ts'
import type { Ctx } from '../engine/context.ts'
import {
  MEMORY_ABSTRACT_MAX,
  MEMORY_CONTENT_MAX,
  proposeMemoryPromotion,
  saveMemoryInTx,
} from './memory.ts'

export const MEMORY_CONSOLIDATION_STATE_KEY = 'memory_consolidation_state'
export const CONSOLIDATION_BASE_BACKOFF_MS = 15 * 60_000
export const CONSOLIDATION_MAX_BACKOFF_MS = 24 * 60 * 60_000
export const CONSOLIDATION_MAX_PROPOSALS_PER_RUN = 5
export const CONSOLIDATION_HIGH_TRUST_WINDOW_MS = 7 * 24 * 60 * 60_000

export interface MemoryConsolidationResult {
  capturedProposals: number
  mergedNotes: number
  archivedShort: number
  tombstoneSkipped: number
}

export interface MemoryConsolidationState {
  lastRunDay?: string
  lastRunAt?: number
  lastResult?: MemoryConsolidationResult
  consecutiveFailures: number
  backoffUntil?: number
  lastError?: string
}

export interface HighTrustCandidate {
  targetScopeKind: Exclude<MemoryScopeKind, 'plan'>
  targetScopeId: string
  key: string
  abstract: string
  content?: string
  sourceRef: string
}

const inFlightDbs = new Set<Db>()

function utcDayKey(ts: number): string {
  return new Date(ts).toISOString().slice(0, 10)
}

function normalizeAbstractForMerge(raw: string): string {
  return raw
    .toLowerCase()
    .replace(/[\s。，、；：,.!?;:'"`]+/g, ' ')
    .trim()
}

function clipAbstract(raw: string): string {
  const clean = raw.replace(/\s+/g, ' ').trim()
  if (clean.length <= MEMORY_ABSTRACT_MAX) return clean
  return `${clean.slice(0, Math.max(1, MEMORY_ABSTRACT_MAX - 1)).trimEnd()}…`
}

const EXPLICIT_RULES: ReadonlyArray<{ key: string; pattern: RegExp }> = [
  {
    key: 'git.push_policy',
    pattern: /(?:不要|禁止|默认不|未获.*不|never|do not|don't)\s*(?:自动\s*)?(?:push|推送)/i,
  },
  {
    key: 'git.commit_style',
    pattern: /(?:commit|提交).{0,20}(?:conventional|规范|风格|格式|中文|英文)/i,
  },
  {
    key: 'verify.device',
    pattern: /(?:真机|模拟器|iphone|simulator|device).{0,24}(?:优先|验证|复验|测试|prefer|use)/i,
  },
  {
    key: 'verify.strategy',
    pattern: /(?:复验|验证).{0,24}(?:必须|一定要|先.*再|禁止只靠|must|always)/i,
  },
  {
    key: 'workflow.approval_policy',
    pattern: /(?:不要|不用|不需要).{0,16}(?:二次|重复)?(?:重批|审批|确认)|(?:re-?approv)/i,
  },
]

const REMEMBER_DIRECTIVE_RE =
  /^(?:记住|请记住|以后都|以后统一|always remember|from now on,?\s*always)[:：,\s]+(.+)$/i

/**
 * Extracts durable preference candidates strictly from human (`speaker === 'person'`) utterances.
 * Never consumes assistant, router, role, or worker prose.
 */
export function extractHighTrustHumanCandidates(
  entries: readonly { id: number; text: string; planId?: number; to?: string }[],
): HighTrustCandidate[] {
  const out: HighTrustCandidate[] = []
  const seenKeys = new Set<string>()
  for (const entry of entries) {
    const clean = entry.text.replace(/\s+/g, ' ').trim()
    if (!clean || clean.length < 4) continue
    let matchedKey: string | undefined
    let rawAbstract = clean
    const dirMatch = REMEMBER_DIRECTIVE_RE.exec(clean)
    if (dirMatch?.[1]) {
      rawAbstract = dirMatch[1].trim()
      for (const r of EXPLICIT_RULES) {
        if (r.pattern.test(rawAbstract)) {
          matchedKey = r.key
          break
        }
      }
      if (!matchedKey) {
        matchedKey = `workflow.pref_c${entry.id}`
      }
    } else {
      for (const r of EXPLICIT_RULES) {
        if (r.pattern.test(clean)) {
          matchedKey = r.key
          break
        }
      }
    }
    if (!matchedKey || seenKeys.has(matchedKey)) continue
    seenKeys.add(matchedKey)
    const abstract = clipAbstract(rawAbstract)
    if (!abstract) continue
    out.push({
      targetScopeKind: 'global',
      targetScopeId: '',
      key: matchedKey,
      abstract,
      ...(clean.length > MEMORY_ABSTRACT_MAX
        ? { content: clean.slice(0, MEMORY_CONTENT_MAX) }
        : {}),
      sourceRef: `conversation:${entry.id}`,
    })
  }
  return out
}

export function runMemoryConsolidation(
  c: Pick<Ctx, 'db' | 'now' | 'log' | 'notifyChange'> & Partial<Pick<Ctx, 'timing'>>,
  opts?: { captureHook?: () => void },
): MemoryConsolidationResult {
  const now = c.now()
  let capturedProposals = 0
  let mergedNotes = 0
  let archivedShort = 0
  let tombstoneSkipped = 0

  opts?.captureHook?.()

  // Phase 1: capture high-trust candidates strictly into pending promotion proposals (never auto-confirm).
  const humanEntries = listRecentHumanConversationEntries(
    c.db,
    now - CONSOLIDATION_HIGH_TRUST_WINDOW_MS,
    100,
  )
  const candidates: Array<HighTrustCandidate & { sourceMemoryId?: number; planId?: number }> =
    extractHighTrustHumanCandidates(humanEntries)

  const shortHumanMemories = listHumanSourcedShortMemoriesWithoutProposal(c.db, 50)
  for (const m of shortHumanMemories) {
    const planId =
      m.scopeKind === 'plan' && /^[1-9]\d*$/.test(m.scopeId) ? Number(m.scopeId) : undefined
    candidates.push({
      sourceMemoryId: m.id,
      ...(planId !== undefined ? { planId } : {}),
      targetScopeKind: 'global',
      targetScopeId: '',
      key: m.key,
      abstract: m.abstract,
      ...(m.content ? { content: m.content } : {}),
      sourceRef: m.sourceRef ?? `memory:${m.id}`,
    })
  }

  for (const cand of candidates) {
    if (capturedProposals >= CONSOLIDATION_MAX_PROPOSALS_PER_RUN) break
    const existingTarget = findActiveMemoryByScopeKey(
      c.db,
      cand.targetScopeKind,
      cand.targetScopeId,
      cand.key,
    )
    if (existingTarget && existingTarget.trust === 'confirmed') continue
    if (hasPendingPromotionForTargetKey(c.db, cand.targetScopeKind, cand.targetScopeId, cand.key))
      continue

    const tombstone = findEffectiveDeletedTombstone(
      c.db,
      cand.targetScopeKind,
      cand.targetScopeId,
      cand.key,
    )
    if (tombstone) {
      tombstoneSkipped += 1
      journal(
        c,
        'memory.tombstone_blocked',
        { ref: `M-${tombstone.id}` },
        {
          tombstoneId: tombstone.id,
          targetScopeKind: cand.targetScopeKind,
          targetScopeId: cand.targetScopeId,
          key: cand.key,
          by: 'consolidation',
        },
      )
      continue
    }

    let sourceMemoryId = cand.sourceMemoryId
    if (!sourceMemoryId) {
      // Stage as a short-term human-sourced note (never confirmed) so human reviews promotion proposal.
      const existingStage = findActiveMemoryByScopeKey(c.db, 'global', '', cand.key)
      if (existingStage && existingStage.trust === 'note' && !existingStage.promotionProposal) {
        sourceMemoryId = existingStage.id
      } else if (!existingStage) {
        const staged = tx(c.db, () =>
          saveMemoryInTx(c, {
            horizon: 'short',
            scopeKind: 'global',
            scopeId: '',
            trust: 'note',
            key: cand.key,
            abstract: cand.abstract,
            content: cand.content,
            sourceKind: 'human',
            sourceRef: cand.sourceRef,
            createdBy: 'consolidation',
          }),
        )
        if (!staged.ok) continue
        sourceMemoryId = staged.memory.id
      } else {
        continue
      }
    }

    const proposed = proposeMemoryPromotion(c, {
      sourceMemoryId,
      ...(cand.planId !== undefined ? { planId: cand.planId } : {}),
      targetScopeKind: cand.targetScopeKind,
      targetScopeId: cand.targetScopeId,
      key: cand.key,
      abstract: cand.abstract,
      content: cand.content,
      reason: `idle consolidation (${cand.sourceRef})`,
      by: 'consolidation',
    })
    if (proposed.ok) {
      capturedProposals += 1
    }
  }

  // Phase 2: lint expired/stale short memories & auto-merge redundant notes.
  const staleMs = c.timing?.memoryShortStaleMs ?? 14 * 24 * 60 * 60_000
  const staleBeforeAt = staleMs > 0 ? now - staleMs : undefined
  tx(c.db, () => {
    const expiredOrStale = listExpiredOrStaleShortMemories(c.db, { now, staleBeforeAt, limit: 200 })
    for (const m of expiredOrStale) {
      markMemoryStatus(c.db, m.id, 'archived', now)
      archivedShort += 1
    }

    const confirmedRows = listActiveConfirmedMemories(c.db, 500)
    const confirmedExact = new Set<string>()
    const confirmedGlobal = new Set<string>()
    for (const cm of confirmedRows) {
      const norm = normalizeAbstractForMerge(cm.abstract)
      if (!norm) continue
      confirmedExact.add(`${cm.scopeKind}\0${cm.scopeId}\0${cm.key}\0${norm}`)
      if (cm.scopeKind === 'global') {
        confirmedGlobal.add(`${cm.key}\0${norm}`)
      }
    }

    const activeNotes = listActiveNoteMemories(c.db, 200)
    const notesByGroup = new Map<string, typeof activeNotes>()
    for (const nm of activeNotes) {
      const norm = normalizeAbstractForMerge(nm.abstract)
      if (!norm) continue
      if (
        confirmedExact.has(`${nm.scopeKind}\0${nm.scopeId}\0${nm.key}\0${norm}`) ||
        confirmedGlobal.has(`${nm.key}\0${norm}`)
      ) {
        if (!nm.promotionProposal) {
          markMemoryStatus(c.db, nm.id, 'superseded', now)
          mergedNotes += 1
          continue
        }
      }
      const gKey = `${nm.scopeKind}\0${nm.scopeId}\0${norm}`
      const arr = notesByGroup.get(gKey)
      if (arr) arr.push(nm)
      else notesByGroup.set(gKey, [nm])
    }

    for (const group of notesByGroup.values()) {
      if (group.length < 2) continue
      group.sort((a, b) => b.updatedAt - a.updatedAt || b.id - a.id)
      const keeper = group[0]!
      const extraContents: string[] = []
      if (keeper.content?.trim()) extraContents.push(keeper.content.trim())
      let contentChanged = false
      for (let i = 1; i < group.length; i++) {
        const dup = group[i]!
        if (dup.promotionProposal) continue
        const dupContent = dup.content?.trim()
        if (dupContent && !extraContents.includes(dupContent)) {
          extraContents.push(dupContent)
          contentChanged = true
        }
        markMemoryStatus(c.db, dup.id, 'superseded', now)
        mergedNotes += 1
      }
      if (contentChanged) {
        const mergedContent = extraContents.join('\n\n').slice(0, MEMORY_CONTENT_MAX)
        updateMemoryRow(c.db, keeper.id, {
          horizon: keeper.horizon,
          scopeKind: keeper.scopeKind,
          scopeId: keeper.scopeId,
          trust: keeper.trust,
          key: keeper.key,
          abstract: keeper.abstract,
          content: mergedContent || null,
          updatedAt: now,
          expiresAt: keeper.expiresAt ?? null,
        })
      }
    }
  })

  const result: MemoryConsolidationResult = {
    capturedProposals,
    mergedNotes,
    archivedShort,
    tombstoneSkipped,
  }
  journal(c, 'memory.consolidated', {}, { ...result })
  if (capturedProposals > 0 || mergedNotes > 0 || archivedShort > 0) {
    c.notifyChange?.({ kind: 'memory' })
  }
  return result
}

export function maybeRunIdleMemoryConsolidation(
  c: Pick<Ctx, 'db' | 'now' | 'timing' | 'mainSession' | 'log' | 'notifyChange'>,
  opts?: { runImpl?: typeof runMemoryConsolidation },
): { ran: boolean; skippedReason?: string; result?: MemoryConsolidationResult; error?: string } {
  if (inFlightDbs.has(c.db)) return { ran: false, skippedReason: 'in_flight' }
  const idleMs = c.timing.memoryConsolidationIdleMs ?? 0
  if (idleMs <= 0) return { ran: false, skippedReason: 'disabled' }
  if (c.mainSession.isBusy?.()) return { ran: false, skippedReason: 'session_busy' }

  const now = c.now()
  let state: MemoryConsolidationState = { consecutiveFailures: 0 }
  try {
    const loaded = getStateJson<MemoryConsolidationState>(c.db, MEMORY_CONSOLIDATION_STATE_KEY)
    if (loaded && typeof loaded === 'object') {
      state = {
        ...loaded,
        consecutiveFailures: Number.isFinite(loaded.consecutiveFailures)
          ? loaded.consecutiveFailures
          : 0,
      }
    }
  } catch {
    return { ran: false, skippedReason: 'state_unreadable' }
  }

  const today = utcDayKey(now)
  if (state.lastRunDay === today) return { ran: false, skippedReason: 'already_ran_today' }
  if (typeof state.backoffUntil === 'number' && now < state.backoffUntil) {
    return { ran: false, skippedReason: 'backoff' }
  }

  const lastActivityAt = getLatestConversationAt(c.db)
  if (lastActivityAt <= 0 || now - lastActivityAt < idleMs) {
    return { ran: false, skippedReason: 'not_idle' }
  }

  inFlightDbs.add(c.db)
  try {
    const result = (opts?.runImpl ?? runMemoryConsolidation)(c)
    setStateJson(c.db, MEMORY_CONSOLIDATION_STATE_KEY, {
      lastRunDay: today,
      lastRunAt: now,
      lastResult: result,
      consecutiveFailures: 0,
    } satisfies MemoryConsolidationState)
    return { ran: true, result }
  } catch (err) {
    const failures = state.consecutiveFailures + 1
    const delay = Math.min(
      CONSOLIDATION_MAX_BACKOFF_MS,
      CONSOLIDATION_BASE_BACKOFF_MS * 2 ** (failures - 1),
    )
    const errMsg = (err instanceof Error ? err.message : String(err)).slice(0, 300)
    try {
      setStateJson(c.db, MEMORY_CONSOLIDATION_STATE_KEY, {
        ...state,
        consecutiveFailures: failures,
        backoffUntil: now + delay,
        lastError: errMsg,
      } satisfies MemoryConsolidationState)
      journal(c, 'memory.consolidation_failed', {}, { failures, backoffMs: delay, error: errMsg })
    } catch {
      // Graceful degradation: never crash hub drain loop on consolidation failure.
    }
    return { ran: false, error: errMsg }
  } finally {
    inFlightDbs.delete(c.db)
  }
}
