// Idle-period memory self-consolidation (pure 0-token structural lint) with lock-free
// re-entry guard, daily rate cap, note deduplication/merging, stale/expired short-memory
// archiving, and exponential failure backoff with graceful degradation.
// Semantic preference capture and promotion stay in language-agnostic LLM/UI channels
// (`sa_memories`, question-card "Remember", `propose_memory_promotion`).
import { getLatestConversationAt } from '../repos/conversations.ts'
import { getStateJson, setStateJson } from '../repos/kv.ts'
import {
  listActiveConfirmedMemories,
  listActiveNoteMemories,
  listExpiredOrStaleShortMemories,
  markMemoryStatus,
  updateMemoryRow,
} from '../repos/memory.ts'
import { tx, type Db } from '../store/db.ts'
import { journal } from '../store/journal.ts'
import type { Ctx } from '../engine/context.ts'
import { MEMORY_CONTENT_MAX } from './memory.ts'

export const MEMORY_CONSOLIDATION_STATE_KEY = 'memory_consolidation_state'
export const CONSOLIDATION_BASE_BACKOFF_MS = 15 * 60_000
export const CONSOLIDATION_MAX_BACKOFF_MS = 24 * 60 * 60_000

export interface MemoryConsolidationResult {
  mergedNotes: number
  archivedShort: number
}

export interface MemoryConsolidationState {
  lastRunDay?: string
  lastRunAt?: number
  lastResult?: MemoryConsolidationResult
  consecutiveFailures: number
  backoffUntil?: number
  lastError?: string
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

export function runMemoryConsolidation(
  c: Pick<Ctx, 'db' | 'now' | 'log' | 'notifyChange'> & Partial<Pick<Ctx, 'timing'>>,
  opts?: { captureHook?: () => void },
): MemoryConsolidationResult {
  const now = c.now()
  let mergedNotes = 0
  let archivedShort = 0

  opts?.captureHook?.()

  // Lint expired/stale short memories & auto-merge redundant notes (language-agnostic, 0 tokens).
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
    mergedNotes,
    archivedShort,
  }
  journal(c, 'memory.consolidated', {}, { ...result })
  if (mergedNotes > 0 || archivedShort > 0) {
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
