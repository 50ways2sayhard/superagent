// C3 conversational control-plane proposals (`control_proposal` table), L1/L2 risk
// confirmation mode, optimistic-locking baseHash checks, idempotent confirm/cancel,
// and per-trigger attachment buffers (proposal cards + action receipts).
import { createHash, randomUUID } from 'node:crypto'
import { endTicket, liveTicket, notePhase, type Ctx } from '../engine/context.ts'
import { journal } from '../store/journal.ts'
import { hasActiveAssignment } from '../repos/assignments.ts'
import {
  getProposalById,
  hasActivePendingProposalForSourceTicket,
  insertProposal,
  listExpiredPendingProposals,
  listProposalsFiltered,
  markProposalsExpired,
  resolveProposalStatus,
  type ControlConfirmMode,
  type ControlProposalDiff,
  type ControlProposalDiffItem,
  type ControlProposalRecord,
  type ControlProposalStatus,
  type ControlRiskLevel,
} from '../repos/control-proposals.ts'
import { hasPendingRoleCardEffect } from '../repos/effects.ts'
import { getState, hasState, setState } from '../repos/kv.ts'
import { hasQueuedHandbackTrigger } from '../repos/triggers.ts'
import { tx } from '../store/db.ts'

export type {
  ControlConfirmMode,
  ControlProposalDiff,
  ControlProposalDiffItem,
  ControlProposalRecord,
  ControlProposalStatus,
  ControlRiskLevel,
}

export const DEFAULT_PROPOSAL_TTL_MS = 10 * 60_000
const MAX_TRIGGER_BUFFER = 200
const CONFIRM_MODE_KEY = 'control_confirm_mode'
const ADMIN_ONLY_PROPOSAL_DOMAINS = new Set([
  'projects',
  'roles',
  'executors',
  'settings',
  'cron',
  'hooks',
  'integrations',
  'status',
  'terminal',
  'preview',
  'memories',
])

export interface ControlProposalCardPayload {
  proposalId: string
  domain: string
  action: string
  riskLevel: ControlRiskLevel
  status: ControlProposalStatus
  summary: string
  diff: ControlProposalDiff
  sourceTicketId?: string
  createdAt: number
  expiresAt: number
  resolvedAt?: number
  resolvedBy?: string
}

export interface ControlActionReceipt {
  domain: string
  action: string
  target?: string
  summary: string
  proposalId?: string
  navSection?: string
}

export interface CreateProposalInput {
  triggerId: string
  actor: string
  clientSessionId?: string
  domain: string
  action: string
  riskLevel: ControlRiskLevel
  summary: string
  diff: ControlProposalDiff
  sourceTicketId?: string
  payload: Record<string, unknown>
  baseHash?: string
  ttlMs?: number
}

export type ProposalExecOutcome =
  | { ok: true; result?: Record<string, unknown>; receipt?: ControlActionReceipt }
  | { ok: false; status: number; code: string; error: string }

export type ProposalConfirmResult =
  | {
      ok: true
      proposal: ControlProposalRecord
      result?: Record<string, unknown>
      receipt?: ControlActionReceipt
    }
  | { ok: false; status: number; code: string; error: string; proposal?: ControlProposalRecord }

export type ProposalCancelResult =
  | { ok: true; proposal: ControlProposalRecord }
  | { ok: false; status: number; code: string; error: string; proposal?: ControlProposalRecord }

export interface ControlProposalStore {
  getConfirmMode(): ControlConfirmMode
  setConfirmMode(
    by: string,
    mode: ControlConfirmMode,
    audit?: { triggerId?: string; proposalId?: string; via?: string },
  ): ControlConfirmMode
  shouldRequireProposal(riskLevel: ControlRiskLevel, opts?: { forceConfirm?: boolean }): boolean
  createProposal(input: CreateProposalInput): ControlProposalRecord
  getProposal(proposalId: string): ControlProposalRecord | null
  listProposals(opts?: {
    status?: ControlProposalStatus
    actor?: string
    limit?: number
  }): ControlProposalRecord[]
  cancelProposal(
    proposalId: string,
    by: { login: string; admin: boolean },
    via?: 'gui' | 'conversational_control',
  ): ProposalCancelResult
  confirmProposal(
    proposalId: string,
    by: { login: string; admin: boolean },
    execute: (prop: ControlProposalRecord) => Promise<ProposalExecOutcome>,
    currentHashFor: (prop: ControlProposalRecord) => string | null,
    via?: 'gui' | 'conversational_control',
  ): Promise<ProposalConfirmResult>
  recordReceipt(triggerId: string, receipt: ControlActionReceipt): void
  takeTriggerAttachments(triggerId: string): {
    proposalCards: ControlProposalCardPayload[]
    actionReceipts: ControlActionReceipt[]
  }
}

export function toProposalCard(rec: ControlProposalRecord): ControlProposalCardPayload {
  return {
    proposalId: rec.id,
    domain: rec.domain,
    action: rec.action,
    riskLevel: rec.riskLevel,
    status: rec.status,
    summary: rec.summary,
    diff: rec.diff,
    ...(rec.sourceTicketId ? { sourceTicketId: rec.sourceTicketId } : {}),
    createdAt: rec.createdAt,
    expiresAt: rec.expiresAt,
    ...(rec.resolvedAt !== undefined ? { resolvedAt: rec.resolvedAt } : {}),
    ...(rec.resolvedBy ? { resolvedBy: rec.resolvedBy } : {}),
  }
}

export function computeBaseHash(snapshot: unknown): string {
  return createHash('sha256').update(JSON.stringify(snapshot)).digest('hex')
}

export function buildPromptDiffSnippet(before: string, after: string): string {
  const bLines = before
    .split('\n')
    .map((l) => l.trim())
    .filter(Boolean)
  const aLines = after
    .split('\n')
    .map((l) => l.trim())
    .filter(Boolean)
  const bSet = new Set(bLines)
  const aSet = new Set(aLines)
  const added = aLines.filter((l) => !bSet.has(l))
  const removed = bLines.filter((l) => !aSet.has(l))
  const parts: string[] = []
  for (const r of removed.slice(0, 2)) parts.push(`- ${r}`)
  for (const a of added.slice(0, 3)) parts.push(`+ ${a}`)
  let text = parts.join('\n')
  if (!text) {
    const compactAfter = after.replace(/\s+/g, ' ').trim()
    text = compactAfter.slice(0, 240)
  }
  return text.length > 260 ? `${text.slice(0, 259).trimEnd()}…` : text
}

export function createProposalStore(c: Ctx, opts?: { ttlMs?: number }): ControlProposalStore {
  const defaultTtlMs = opts?.ttlMs ?? DEFAULT_PROPOSAL_TTL_MS
  const inFlight = new Set<string>()
  const cardsByTrigger = new Map<string, ControlProposalCardPayload[]>()
  const receiptsByTrigger = new Map<string, ControlActionReceipt[]>()

  const pruneMap = <T>(map: Map<string, T>) => {
    while (map.size > MAX_TRIGGER_BUFFER) {
      const oldest = map.keys().next().value
      if (oldest === undefined) break
      map.delete(oldest)
    }
  }

  const syncHandbackSourceTicket = (
    sourceTicketId: string | undefined,
    event: 'created' | 'applied' | 'rejected' | 'expired' | 'stale',
  ) => {
    if (!sourceTicketId) return
    let touched = false
    tx(c.db, () => {
      if (!liveTicket(c, sourceTicketId)) return
      touched = true
      if (event === 'applied') {
        const hasOtherPending = hasActivePendingProposalForSourceTicket(
          c.db,
          sourceTicketId,
          c.now(),
        )
        const hasActiveAssign = hasActiveAssignment(c.db, sourceTicketId)
        const hasPendingRoleCard = hasPendingRoleCardEffect(c.db, sourceTicketId)
        const hasRoleActive = hasState(c.db, `role_session_active:${sourceTicketId}`)
        const hasQueuedHandback = hasQueuedHandbackTrigger(c.db, sourceTicketId)
        if (
          !hasOtherPending &&
          !hasActiveAssign &&
          !hasPendingRoleCard &&
          !hasRoleActive &&
          !hasQueuedHandback
        ) {
          endTicket(c, sourceTicketId, 'proposal_applied')
          return
        }
      }
      notePhase(c, sourceTicketId)
    })
    if (touched) {
      c.notifyChange?.({ kind: 'ticket', ticketId: sourceTicketId })
    }
  }

  const sweepExpired = () => {
    const nowMs = c.now()
    const expired = listExpiredPendingProposals(c.db, nowMs)
    if (expired.length === 0) return
    tx(c.db, () => {
      markProposalsExpired(
        c.db,
        expired.map((r) => r.id),
        nowMs,
      )
    })
    const sourceTicketIds = new Set<string>()
    for (const row of expired) {
      c.notifyChange?.({ kind: 'proposal', proposalId: row.id })
      if (row.sourceTicketId) sourceTicketIds.add(row.sourceTicketId)
    }
    for (const tid of sourceTicketIds) {
      syncHandbackSourceTicket(tid, 'expired')
    }
  }

  const getConfirmMode = (): ControlConfirmMode =>
    getState(c.db, CONFIRM_MODE_KEY) === 'strict' ? 'strict' : 'tiered'

  const setConfirmMode: ControlProposalStore['setConfirmMode'] = (by, mode, audit) => {
    const normalized: ControlConfirmMode = mode === 'strict' ? 'strict' : 'tiered'
    tx(c.db, () => {
      setState(c.db, CONFIRM_MODE_KEY, normalized)
      journal(
        c,
        'settings.updated',
        { ...(audit?.triggerId ? { triggerId: audit.triggerId } : {}) },
        {
          by,
          controlConfirmMode: normalized,
          ...(audit?.via ? { via: audit.via } : {}),
          ...(audit?.proposalId ? { proposalId: audit.proposalId } : {}),
        },
      )
    })
    c.notifyChange?.({ kind: 'settings' })
    return normalized
  }

  const shouldRequireProposal = (
    riskLevel: ControlRiskLevel,
    opts?: { forceConfirm?: boolean },
  ): boolean => opts?.forceConfirm === true || riskLevel === 'L2' || getConfirmMode() === 'strict'

  const getProposal = (proposalId: string): ControlProposalRecord | null => {
    sweepExpired()
    return getProposalById(c.db, proposalId)
  }

  const listProposals: ControlProposalStore['listProposals'] = (listOpts = {}) => {
    sweepExpired()
    return listProposalsFiltered(c.db, listOpts)
  }

  const createProposal: ControlProposalStore['createProposal'] = (input) => {
    const id = `prop_${randomUUID().replace(/-/g, '').slice(0, 16)}`
    const nowMs = c.now()
    const ttlMs = input.ttlMs ?? defaultTtlMs
    const expiresAt = nowMs + ttlMs
    tx(c.db, () => {
      insertProposal(c.db, {
        id,
        triggerId: input.triggerId,
        actor: input.actor,
        clientSessionId: input.clientSessionId,
        domain: input.domain,
        action: input.action,
        riskLevel: input.riskLevel,
        summary: input.summary,
        diff: input.diff,
        payload: input.payload,
        baseHash: input.baseHash,
        createdAt: nowMs,
        expiresAt,
      })
      journal(
        c,
        'control.proposal_created',
        { triggerId: input.triggerId },
        {
          proposalId: id,
          domain: input.domain,
          action: input.action,
          riskLevel: input.riskLevel,
          by: input.actor,
          via: 'conversational_control',
        },
      )
    })
    const rec: ControlProposalRecord = {
      id,
      triggerId: input.triggerId,
      actor: input.actor,
      ...(input.clientSessionId ? { clientSessionId: input.clientSessionId } : {}),
      domain: input.domain,
      action: input.action,
      riskLevel: input.riskLevel,
      summary: input.summary,
      diff: input.diff,
      ...(input.diff.sourceTicketId ? { sourceTicketId: input.diff.sourceTicketId } : {}),
      payload: input.payload,
      ...(input.baseHash ? { baseHash: input.baseHash } : {}),
      status: 'pending',
      createdAt: nowMs,
      expiresAt,
    }
    const existing = cardsByTrigger.get(input.triggerId) ?? []
    existing.push(toProposalCard(rec))
    cardsByTrigger.set(input.triggerId, existing)
    pruneMap(cardsByTrigger)
    c.notifyChange?.({ kind: 'proposal', proposalId: id })
    syncHandbackSourceTicket(rec.sourceTicketId, 'created')
    return rec
  }

  const cancelProposal: ControlProposalStore['cancelProposal'] = (
    proposalId,
    by,
    via = 'conversational_control',
  ) => {
    sweepExpired()
    const existing = getProposal(proposalId)
    if (!existing)
      return {
        ok: false,
        status: 404,
        code: 'NOT_FOUND',
        error: `proposal not found: ${proposalId}`,
      }
    if (!by.admin && existing.actor !== by.login) {
      return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
    }
    if (existing.status === 'expired') {
      return {
        ok: false,
        status: 409,
        code: 'PROPOSAL_EXPIRED',
        error: 'proposal expired',
        proposal: existing,
      }
    }
    if (existing.status !== 'pending') {
      return {
        ok: false,
        status: 409,
        code: 'PROPOSAL_NOT_PENDING',
        error: `proposal is already ${existing.status}`,
        proposal: existing,
      }
    }
    const nowMs = c.now()
    tx(c.db, () => {
      resolveProposalStatus(c.db, {
        id: proposalId,
        status: 'rejected',
        resolvedAt: nowMs,
        resolvedBy: by.login,
      })
      journal(
        c,
        'control.proposal_rejected',
        { triggerId: existing.triggerId },
        {
          proposalId,
          domain: existing.domain,
          action: existing.action,
          by: by.login,
          via,
        },
      )
    })
    const updated: ControlProposalRecord = {
      ...existing,
      status: 'rejected',
      resolvedAt: nowMs,
      resolvedBy: by.login,
    }
    c.notifyChange?.({ kind: 'proposal', proposalId })
    syncHandbackSourceTicket(existing.sourceTicketId, 'rejected')
    return { ok: true, proposal: updated }
  }

  const confirmProposal: ControlProposalStore['confirmProposal'] = async (
    proposalId,
    by,
    execute,
    currentHashFor,
    via = 'conversational_control',
  ) => {
    if (inFlight.has(proposalId)) {
      return {
        ok: false,
        status: 409,
        code: 'PROPOSAL_IN_FLIGHT',
        error: 'proposal confirmation already in progress',
      }
    }
    inFlight.add(proposalId)
    try {
      sweepExpired()
      const existing = getProposal(proposalId)
      if (!existing)
        return {
          ok: false,
          status: 404,
          code: 'NOT_FOUND',
          error: `proposal not found: ${proposalId}`,
        }
      if (ADMIN_ONLY_PROPOSAL_DOMAINS.has(existing.domain)) {
        if (!by.admin) {
          return { ok: false, status: 403, code: 'ADMIN_ONLY', error: 'admin only' }
        }
      } else if (!by.admin && existing.actor !== by.login) {
        return { ok: false, status: 403, code: 'FORBIDDEN', error: 'forbidden' }
      }
      if (existing.status === 'expired' || c.now() >= existing.expiresAt) {
        if (existing.status === 'pending') {
          const nowMs = c.now()
          tx(c.db, () => {
            resolveProposalStatus(c.db, {
              id: proposalId,
              status: 'expired',
              resolvedAt: nowMs,
            })
          })
          c.notifyChange?.({ kind: 'proposal', proposalId })
          syncHandbackSourceTicket(existing.sourceTicketId, 'expired')
        }
        const refreshed = getProposal(proposalId) ?? { ...existing, status: 'expired' as const }
        return {
          ok: false,
          status: 409,
          code: 'PROPOSAL_EXPIRED',
          error: 'proposal expired',
          proposal: refreshed,
        }
      }
      if (existing.status !== 'pending') {
        return {
          ok: false,
          status: 409,
          code: 'PROPOSAL_NOT_PENDING',
          error: `proposal is already ${existing.status}`,
          proposal: existing,
        }
      }
      if (existing.baseHash) {
        const curHash = currentHashFor(existing)
        if (curHash !== null && curHash !== existing.baseHash) {
          const nowMs = c.now()
          tx(c.db, () => {
            resolveProposalStatus(c.db, {
              id: proposalId,
              status: 'stale',
              resolvedAt: nowMs,
              resolvedBy: by.login,
            })
            journal(
              c,
              'control.proposal_stale',
              { triggerId: existing.triggerId },
              {
                proposalId,
                domain: existing.domain,
                action: existing.action,
                by: by.login,
                via,
              },
            )
          })
          const staleRec: ControlProposalRecord = {
            ...existing,
            status: 'stale',
            resolvedAt: nowMs,
            resolvedBy: by.login,
          }
          c.notifyChange?.({ kind: 'proposal', proposalId })
          syncHandbackSourceTicket(existing.sourceTicketId, 'stale')
          return {
            ok: false,
            status: 409,
            code: 'PROPOSAL_STALE',
            error: 'proposal stale: underlying configuration changed since proposal was created',
            proposal: staleRec,
          }
        }
      }

      const outcome = await execute(existing)
      if (!outcome.ok) {
        return {
          ok: false,
          status: outcome.status,
          code: outcome.code,
          error: outcome.error,
          proposal: existing,
        }
      }

      const nowMs = c.now()
      tx(c.db, () => {
        resolveProposalStatus(c.db, {
          id: proposalId,
          status: 'applied',
          resolvedAt: nowMs,
          resolvedBy: by.login,
          result: outcome.result,
          requirePending: true,
        })
        journal(
          c,
          'control.proposal_applied',
          { triggerId: existing.triggerId },
          {
            proposalId,
            domain: existing.domain,
            action: existing.action,
            by: by.login,
            via,
          },
        )
      })
      const updated: ControlProposalRecord = {
        ...existing,
        status: 'applied',
        ...(outcome.result ? { result: outcome.result } : {}),
        resolvedAt: nowMs,
        resolvedBy: by.login,
      }
      c.notifyChange?.({ kind: 'proposal', proposalId })
      syncHandbackSourceTicket(existing.sourceTicketId, 'applied')
      return {
        ok: true,
        proposal: updated,
        ...(outcome.result ? { result: outcome.result } : {}),
        ...(outcome.receipt ? { receipt: outcome.receipt } : {}),
      }
    } finally {
      inFlight.delete(proposalId)
    }
  }

  const recordReceipt: ControlProposalStore['recordReceipt'] = (triggerId, receipt) => {
    if (!triggerId) return
    const existing = receiptsByTrigger.get(triggerId) ?? []
    existing.push(receipt)
    receiptsByTrigger.set(triggerId, existing)
    pruneMap(receiptsByTrigger)
  }

  const takeTriggerAttachments: ControlProposalStore['takeTriggerAttachments'] = (triggerId) => {
    const proposalCards = cardsByTrigger.get(triggerId) ?? []
    const actionReceipts = receiptsByTrigger.get(triggerId) ?? []
    cardsByTrigger.delete(triggerId)
    receiptsByTrigger.delete(triggerId)
    return { proposalCards, actionReceipts }
  }

  return {
    getConfirmMode,
    setConfirmMode,
    shouldRequireProposal,
    createProposal,
    getProposal,
    listProposals,
    cancelProposal,
    confirmProposal,
    recordReceipt,
    takeTriggerAttachments,
  }
}
