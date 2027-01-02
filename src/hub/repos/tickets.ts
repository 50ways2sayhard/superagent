import type { ChannelAddress } from '../../domain/trigger.ts'
import type {
  ActivityView,
  ClaudePermissionMode,
  CodexSandboxPolicy,
  ContextItem,
  ProjectWorkspace,
  ThinkingLevel,
} from '../../protocol/assignment.ts'
import type { ExternalIssueRef } from '../../protocol/external-issues.ts'
import type { Db } from '../store/db.ts'
import { mapSlimActivitySummary, type LatestAssignmentSummary } from './assignments.ts'
import { getLatestStartedAssignee, isMissingTicketSummaryJournalColsError } from './journal.ts'
import {
  actorTextPairKey,
  forEachActorTextPairChunk,
  forEachPositiveIntIdChunk,
  forEachStringIdChunk,
  type ActorTextPair,
} from './sql.ts'

// What Placement needs to know about a Ticket (§8.5); stored on the Ticket at accept.
export interface TicketPlacement {
  capability: string
  dataClass: string
  initiator: string
  source: string
  role?: string
  roleUnplaced?: string
  scope?: string
  projectId?: string
  project?: string
  workspace?: ProjectWorkspace
  // Optional external issue link (GitHub / Linear) persisted for triage dedup & badges.
  externalIssue?: ExternalIssueRef
  // Plan mode metadata: 'plan' tickets run in strict read-only mode to draft/revise a Plan.
  mode?: 'work' | 'plan'
  planId?: number
  planStepId?: number
  // Per-session permission mode, sandbox policy, and reasoning effort overrides.
  permissionMode?: ClaudePermissionMode
  sandboxPolicy?: CodexSandboxPolicy
  effort?: ThinkingLevel
  // false: the Ticket waits for its Node instead of migrating (§8.5).
  portable?: boolean
  // Trigger.inPlace: reviews must run on the Node that holds the workspace.
  inPlace?: boolean
  // Lineage when this ticket was branched from a parent ticket (and optional checkpoint).
  parentTicketId?: string
  branchedFromCheckpointId?: string
}

// A thread the Ticket's work lives on (e.g. its PR); when all of them close, the Ticket ends.
export interface FollowedThread {
  threadId: string
  url: string
  closed: boolean
}

export interface ArchivedInfo {
  by: string
  at: number
  reason?: string
}

export interface TicketPlacementMeta {
  role?: string
  roleUnplaced?: string
  project?: string
  initiator?: string
}

export interface TicketSummaryRow {
  id: string
  shortName: string
  placement: TicketPlacementMeta | undefined
  ended: string | null
  archived: string | null
  planId: number | null
  createdAt: number
  longLived: boolean
}

type RawTicketRow = {
  id: string
  short_name: string
  placement: string | null
  ended: string | null
  archived: string | null
  plan_id: number | null
  created_at: number
  long_lived: string | null
}

function parsePlacementMeta(raw: string | null): TicketPlacementMeta | undefined {
  if (!raw) return undefined
  try {
    const parsed = JSON.parse(raw) as {
      role?: unknown
      roleUnplaced?: unknown
      project?: unknown
      initiator?: unknown
    }
    if (!parsed || typeof parsed !== 'object') return undefined
    const role = typeof parsed.role === 'string' ? parsed.role : undefined
    const roleUnplaced = typeof parsed.roleUnplaced === 'string' ? parsed.roleUnplaced : undefined
    const project = typeof parsed.project === 'string' ? parsed.project : undefined
    const initiator =
      typeof parsed.initiator === 'string' && parsed.initiator.trim()
        ? parsed.initiator.trim()
        : undefined
    return {
      ...(role !== undefined ? { role } : {}),
      ...(roleUnplaced !== undefined ? { roleUnplaced } : {}),
      ...(project !== undefined ? { project } : {}),
      ...(initiator !== undefined ? { initiator } : {}),
    }
  } catch {
    return undefined
  }
}

function mapSummaryRow(r: RawTicketRow): TicketSummaryRow {
  return {
    id: r.id,
    shortName: r.short_name,
    placement: parsePlacementMeta(r.placement),
    ended: r.ended,
    archived: r.archived,
    planId: r.plan_id,
    createdAt: r.created_at,
    longLived: Boolean(r.long_lived),
  }
}

export function getTicketMeta(db: Db, ticketId: string): TicketSummaryRow | undefined {
  const row = db
    .prepare(
      "SELECT id, short_name, placement, ended, archived, plan_id, created_at, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE id = ?",
    )
    .get(ticketId) as RawTicketRow | undefined
  return row ? mapSummaryRow(row) : undefined
}

export function getTicketInitiator(db: Db, ticketId: string): string | undefined {
  const row = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(ticketId) as
    | { placement: string | null }
    | undefined
  return row ? parsePlacementMeta(row.placement)?.initiator : undefined
}

export function listTicketInitiatorsByIds(
  db: Db,
  ticketIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, placement FROM ticket WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: string; placement: string | null }[]
    for (const r of rows) {
      const initiator = parsePlacementMeta(r.placement)?.initiator
      if (initiator !== undefined) out.set(r.id, initiator)
    }
  })
  return out
}

export function listTicketDataClassesByIds(
  db: Db,
  ticketIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, placement FROM ticket WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: string; placement: string | null }[]
    for (const r of rows) {
      if (!r.placement) continue
      try {
        const parsed = JSON.parse(r.placement) as { dataClass?: unknown }
        if (typeof parsed.dataClass === 'string' && parsed.dataClass.trim()) {
          out.set(r.id, parsed.dataClass)
        }
      } catch {
        // ignore malformed placement json
      }
    }
  })
  return out
}

const TICKET_SUMMARY_COLUMNS =
  "id, short_name, placement, ended, archived, plan_id, created_at, json_extract(mandate, '$.longLived') AS long_lived"
const TICKET_INITIATOR_MATCH_SQL =
  "CASE WHEN placement IS NOT NULL AND json_valid(placement) AND json_type(placement, '$.initiator') = 'text' THEN TRIM(json_extract(placement, '$.initiator')) END = ?"

export function listLiveTicketSummaries(db: Db, initiator?: string): TicketSummaryRow[] {
  const rows = initiator
    ? (db
        .prepare(
          `SELECT ${TICKET_SUMMARY_COLUMNS} FROM ticket WHERE ended IS NULL AND archived IS NULL AND ${TICKET_INITIATOR_MATCH_SQL} ORDER BY created_at DESC, id DESC`,
        )
        .all(initiator) as unknown as RawTicketRow[])
    : (db
        .prepare(
          `SELECT ${TICKET_SUMMARY_COLUMNS} FROM ticket WHERE ended IS NULL AND archived IS NULL ORDER BY created_at DESC, id DESC`,
        )
        .all() as unknown as RawTicketRow[])
  return rows.map(mapSummaryRow)
}

export function listRecentEndedTicketSummaries(
  db: Db,
  limit: number,
  initiator?: string,
): TicketSummaryRow[] {
  const boundedLimit = Math.max(0, Math.floor(limit))
  if (boundedLimit === 0) return []
  const rows = initiator
    ? (db
        .prepare(
          `SELECT ${TICKET_SUMMARY_COLUMNS} FROM ticket WHERE ended IS NOT NULL AND archived IS NULL AND ${TICKET_INITIATOR_MATCH_SQL} ORDER BY created_at DESC, id DESC LIMIT ?`,
        )
        .all(initiator, boundedLimit) as unknown as RawTicketRow[])
    : (db
        .prepare(
          `SELECT ${TICKET_SUMMARY_COLUMNS} FROM ticket WHERE ended IS NOT NULL AND archived IS NULL ORDER BY created_at DESC, id DESC LIMIT ?`,
        )
        .all(boundedLimit) as unknown as RawTicketRow[])
  return rows.map(mapSummaryRow)
}

export function countUnarchivedEndedTickets(db: Db, initiator?: string): number {
  const row = initiator
    ? (db
        .prepare(
          `SELECT COUNT(*) AS n FROM ticket WHERE ended IS NOT NULL AND archived IS NULL AND ${TICKET_INITIATOR_MATCH_SQL}`,
        )
        .get(initiator) as { n: number } | undefined)
    : (db
        .prepare('SELECT COUNT(*) AS n FROM ticket WHERE ended IS NOT NULL AND archived IS NULL')
        .get() as { n: number } | undefined)
  return row?.n ?? 0
}

export function countPlanTicketProgress(db: Db): Map<number, { total: number; done: number }> {
  const rows = db
    .prepare(
      'SELECT plan_id, COUNT(*) AS total, SUM(CASE WHEN ended IS NOT NULL THEN 1 ELSE 0 END) AS done FROM ticket WHERE plan_id IS NOT NULL AND archived IS NULL GROUP BY plan_id',
    )
    .all() as unknown as { plan_id: number; total: number; done: number }[]
  const map = new Map<number, { total: number; done: number }>()
  for (const r of rows) {
    map.set(r.plan_id, { total: r.total, done: r.done ?? 0 })
  }
  return map
}

export function countPlanTicketProgressForPlan(
  db: Db,
  planId: number,
): { total: number; done: number } | undefined {
  const row = db
    .prepare(
      'SELECT COUNT(*) AS total, SUM(CASE WHEN ended IS NOT NULL THEN 1 ELSE 0 END) AS done FROM ticket WHERE plan_id = ? AND archived IS NULL',
    )
    .get(planId) as { total: number; done: number | null } | undefined
  if (!row || row.total === 0) return undefined
  return { total: row.total, done: row.done ?? 0 }
}

export function ticketExists(db: Db, ticketId: string): boolean {
  return !!db.prepare('SELECT 1 FROM ticket WHERE id = ?').get(ticketId)
}

export function ticketShortNameExists(db: Db, shortName: string): boolean {
  return !!db.prepare('SELECT 1 FROM ticket WHERE short_name = ?').get(shortName)
}

export function isTicketLive(db: Db, ticketId: string): boolean {
  return !!db
    .prepare('SELECT 1 FROM ticket WHERE id = ? AND ended IS NULL AND archived IS NULL')
    .get(ticketId)
}

export function getTicketPlacementRaw<T = TicketPlacement>(db: Db, ticketId: string): T | null {
  const row = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(ticketId) as
    | { placement: string | null }
    | undefined
  return row?.placement ? (JSON.parse(row.placement) as T) : null
}

export function updateTicketPlacement(db: Db, ticketId: string, placement: unknown): void {
  setTicketPlacementJson(db, ticketId, JSON.stringify(placement))
}

export function setTicketPlacementJson(db: Db, ticketId: string, placementJson: string): void {
  db.prepare('UPDATE ticket SET placement = ? WHERE id = ?').run(placementJson, ticketId)
}

export function getTicketChannel(db: Db, ticketId: string): ChannelAddress {
  const row = db.prepare('SELECT channel FROM ticket WHERE id = ?').get(ticketId) as {
    channel: string
  }
  return JSON.parse(row.channel) as ChannelAddress
}

export function listTicketChannelsByIds(
  db: Db,
  ticketIds: readonly string[],
): Map<string, ChannelAddress> {
  const out = new Map<string, ChannelAddress>()
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id, channel FROM ticket WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: string; channel: string | null }[]
    for (const r of rows) {
      if (!r.channel) continue
      try {
        const parsed = JSON.parse(r.channel) as unknown
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
          out.set(r.id, parsed as ChannelAddress)
        }
      } catch {
        // ignore malformed channel json
      }
    }
  })
  return out
}

export function getTicketFollows(db: Db, ticketId: string): FollowedThread[] {
  const row = db.prepare('SELECT follows FROM ticket WHERE id = ?').get(ticketId) as {
    follows: string
  }
  return JSON.parse(row.follows) as FollowedThread[]
}

export function updateTicketFollows(db: Db, ticketId: string, follows: FollowedThread[]): void {
  db.prepare('UPDATE ticket SET follows = ? WHERE id = ?').run(JSON.stringify(follows), ticketId)
}

export function getTicketMandateRaw<T = Record<string, unknown>>(
  db: Db,
  ticketId: string,
): T | undefined {
  const row = db.prepare('SELECT mandate FROM ticket WHERE id = ?').get(ticketId) as
    | { mandate: string }
    | undefined
  return row ? (JSON.parse(row.mandate) as T) : undefined
}

export function getTicketTitleContext(
  db: Db,
  ticketId: string,
):
  | {
      shortName: string
      mandate: { triggerId?: string; rules?: string[]; longLived?: string }
      placement?: TicketPlacement
    }
  | undefined {
  const row = db
    .prepare('SELECT short_name, mandate, placement FROM ticket WHERE id = ?')
    .get(ticketId) as { short_name: string; mandate: string; placement: string | null } | undefined
  if (!row) return undefined
  return {
    shortName: row.short_name,
    mandate: JSON.parse(row.mandate) as {
      triggerId?: string
      rules?: string[]
      longLived?: string
    },
    ...(row.placement ? { placement: JSON.parse(row.placement) as TicketPlacement } : {}),
  }
}

export function getTicketLifecycle(
  db: Db,
  ticketId: string,
):
  | { phase: string | null; ended: string | null; archived: string | null; planId: number | null }
  | undefined {
  const row = db
    .prepare('SELECT phase, ended, archived, plan_id FROM ticket WHERE id = ?')
    .get(ticketId) as
    | {
        phase: string | null
        ended: string | null
        archived: string | null
        plan_id: number | null
      }
    | undefined
  if (!row) return undefined
  return {
    phase: row.phase,
    ended: row.ended,
    archived: row.archived,
    planId: row.plan_id,
  }
}

export function insertTicket(
  db: Db,
  input: {
    id: string
    shortName: string
    mandate: unknown
    channel: ChannelAddress
    placement: TicketPlacement
    planId?: number
    planStepId?: number
    createdAt: number
  },
): void {
  db.prepare(
    'INSERT INTO ticket (id, short_name, mandate, channel, placement, plan_id, plan_step_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
  ).run(
    input.id,
    input.shortName,
    JSON.stringify(input.mandate),
    JSON.stringify(input.channel),
    JSON.stringify(input.placement),
    input.planId ?? null,
    input.planStepId ?? null,
    input.createdAt,
  )
}

export function markTicketEnded(db: Db, ticketId: string, reason: string): boolean {
  return (
    db
      .prepare('UPDATE ticket SET ended = ? WHERE id = ? AND ended IS NULL')
      .run(JSON.stringify({ reason }), ticketId).changes > 0
  )
}

export function markTicketArchived(db: Db, ticketId: string, info: ArchivedInfo): boolean {
  return (
    db
      .prepare('UPDATE ticket SET archived = ? WHERE id = ? AND archived IS NULL')
      .run(JSON.stringify(info), ticketId).changes > 0
  )
}

export function clearTicketArchived(db: Db, ticketId: string): void {
  db.prepare('UPDATE ticket SET archived = NULL WHERE id = ?').run(ticketId)
}

export function reopenTicketRow(db: Db, ticketId: string): void {
  db.prepare('UPDATE ticket SET ended = NULL, archived = NULL WHERE id = ?').run(ticketId)
}

export function updateTicketPhase(db: Db, ticketId: string, phase: string): void {
  db.prepare('UPDATE ticket SET phase = ? WHERE id = ?').run(phase, ticketId)
}

export function findLiveLongLivedTicket(
  db: Db,
  ruleId: string,
  initiator: string,
): string | undefined {
  const row = db
    .prepare(
      "SELECT id FROM ticket WHERE ended IS NULL AND archived IS NULL AND json_extract(mandate, '$.longLived') = ? AND json_extract(placement, '$.initiator') = ? ORDER BY created_at DESC LIMIT 1",
    )
    .get(ruleId, initiator) as { id: string } | undefined
  return row?.id
}

export function hasOtherActiveNonPlanStepTicket(db: Db, excludeTicketId: string): boolean {
  return !!db
    .prepare(
      `SELECT 1 FROM ticket
        WHERE id != ?
          AND ended IS NULL
          AND archived IS NULL
          AND plan_step_id IS NULL
          AND phase IN ('working', 'working/queued')
        LIMIT 1`,
    )
    .get(excludeTicketId)
}

export function listAutoArchiveCandidateIds(db: Db, cutoffAt: number): string[] {
  const rows = db
    .prepare(
      `SELECT t.id
       FROM ticket t
       WHERE t.ended IS NOT NULL
         AND t.archived IS NULL
         AND COALESCE(
           (SELECT j.at FROM journal j WHERE j.ticket_id = t.id AND j.kind = 'ticket.ended' ORDER BY j.seq DESC LIMIT 1),
           t.created_at
         ) <= ?`,
    )
    .all(cutoffAt) as unknown as { id: string }[]
  return rows.map((r) => r.id)
}

export function listOpenTicketRoles(db: Db): { id: string; role: string | null }[] {
  const rows = db
    .prepare(
      "SELECT id, json_extract(placement, '$.role') AS role FROM ticket WHERE ended IS NULL AND archived IS NULL",
    )
    .all() as unknown as { id: string; role: string | null }[]
  return rows.map((r) => ({ id: r.id, role: r.role }))
}

export function listTicketsMissingProjectId(db: Db): { id: string; placement: string }[] {
  const rows = db
    .prepare(
      "SELECT id, placement FROM ticket WHERE placement IS NOT NULL AND json_extract(placement, '$.project') IS NOT NULL AND json_extract(placement, '$.projectId') IS NULL",
    )
    .all() as unknown as { id: string; placement: string }[]
  return rows.map((r) => ({ id: r.id, placement: r.placement }))
}

export function listTicketsWithPlacement(db: Db): { id: string; placement: string }[] {
  const rows = db
    .prepare('SELECT id, placement FROM ticket WHERE placement IS NOT NULL')
    .all() as unknown as {
    id: string
    placement: string
  }[]
  return rows.map((r) => ({ id: r.id, placement: r.placement }))
}

export function listLiveSubscribedTicketIds(db: Db, threadId: string): string[] {
  const rows = db
    .prepare(
      'SELECT s.ticket_id FROM subscription s JOIN ticket t ON t.id = s.ticket_id WHERE s.thread_id = ? AND t.ended IS NULL AND t.archived IS NULL',
    )
    .all(threadId) as unknown as { ticket_id: string }[]
  return rows.map((r) => r.ticket_id)
}

export function addSubscription(db: Db, ticketId: string, threadId: string): void {
  db.prepare('INSERT OR IGNORE INTO subscription (ticket_id, thread_id) VALUES (?, ?)').run(
    ticketId,
    threadId,
  )
}

export function listTicketSubscriptionThreads(db: Db, ticketId: string): string[] {
  const rows = db
    .prepare('SELECT thread_id FROM subscription WHERE ticket_id = ? ORDER BY rowid DESC')
    .all(ticketId) as unknown as { thread_id: string }[]
  return rows.map((r) => r.thread_id)
}

export function findLatestPlanIdForThreadSubscription(
  db: Db,
  threadId: string,
): number | undefined {
  const row = db
    .prepare(
      'SELECT p.id FROM subscription s JOIN plan p ON p.planning_ticket_id = s.ticket_id WHERE s.thread_id = ? AND p.status != 6 ORDER BY p.updated_at DESC, p.id DESC LIMIT 1',
    )
    .get(threadId) as { id: number } | undefined
  return row?.id
}

export function insertTicketInput(
  db: Db,
  ticketId: string,
  triggerId: string | null,
  item: ContextItem,
): number {
  return Number(
    db
      .prepare('INSERT INTO input (ticket_id, trigger_id, item) VALUES (?, ?, ?)')
      .run(ticketId, triggerId, JSON.stringify(item)).lastInsertRowid,
  )
}

export function insertClonedTicketInput(
  db: Db,
  ticketId: string,
  item: ContextItem,
  assignmentId: string,
): number {
  return Number(
    db
      .prepare(
        'INSERT INTO input (ticket_id, trigger_id, item, assignment_id) VALUES (?, NULL, ?, ?)',
      )
      .run(ticketId, JSON.stringify(item), assignmentId).lastInsertRowid,
  )
}

export function listPendingTicketInputs(
  db: Db,
  ticketId: string,
): { id: number; item: ContextItem; triggerId: string | null }[] {
  const rows = db
    .prepare(
      'SELECT id, item, trigger_id FROM input WHERE ticket_id = ? AND assignment_id IS NULL AND role_claimed_at IS NULL ORDER BY id',
    )
    .all(ticketId) as unknown as { id: number; item: string; trigger_id: string | null }[]
  return rows.map((r) => ({
    id: r.id,
    item: JSON.parse(r.item) as ContextItem,
    triggerId: r.trigger_id,
  }))
}

export function listUnboundWorkTicketInputs(
  db: Db,
  ticketId: string,
): { id: number; item: ContextItem; triggerId: string | null }[] {
  const rows = db
    .prepare(
      'SELECT id, item, trigger_id FROM input WHERE ticket_id = ? AND assignment_id IS NULL ORDER BY id',
    )
    .all(ticketId) as unknown as { id: number; item: string; trigger_id: string | null }[]
  return rows.map((r) => ({
    id: r.id,
    item: JSON.parse(r.item) as ContextItem,
    triggerId: r.trigger_id,
  }))
}

export function claimPendingRoleInputs(db: Db, ticketId: string, claimedAt: number): number[] {
  const rows = db
    .prepare(
      'SELECT id FROM input WHERE ticket_id = ? AND assignment_id IS NULL AND role_claimed_at IS NULL ORDER BY id',
    )
    .all(ticketId) as unknown as { id: number }[]
  if (rows.length === 0) return []
  const ids = rows.map((r) => r.id)
  const stmt = db.prepare(
    'UPDATE input SET role_claimed_at = ? WHERE id = ? AND ticket_id = ? AND assignment_id IS NULL AND role_claimed_at IS NULL',
  )
  const claimed: number[] = []
  for (const id of ids) {
    if (Number(stmt.run(claimedAt, id, ticketId).changes) > 0) {
      claimed.push(id)
    }
  }
  return claimed
}

export function hasAnyTicketInputs(db: Db, ticketId: string, inputIds: readonly number[]): boolean {
  if (inputIds.length === 0) return false
  const placeholders = inputIds.map(() => '?').join(', ')
  return !!db
    .prepare(`SELECT 1 FROM input WHERE ticket_id = ? AND id IN (${placeholders}) LIMIT 1`)
    .get(ticketId, ...inputIds)
}

export function bindInputsToAssignment(db: Db, inputIds: number[], assignmentId: string): void {
  if (inputIds.length === 0) return
  const stmt = db.prepare('UPDATE input SET assignment_id = ? WHERE id = ?')
  for (const id of inputIds) {
    stmt.run(assignmentId, id)
  }
}

export function getTicketInputById(
  db: Db,
  ticketId: string,
  inputId: number,
):
  | {
      id: number
      item: ContextItem
      triggerId: string | null
      assignmentId: string | null
      roleClaimedAt: number | null
    }
  | undefined {
  const row = db
    .prepare(
      'SELECT id, item, trigger_id, assignment_id, role_claimed_at FROM input WHERE id = ? AND ticket_id = ?',
    )
    .get(inputId, ticketId) as
    | {
        id: number
        item: string
        trigger_id: string | null
        assignment_id: string | null
        role_claimed_at: number | null
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    item: JSON.parse(row.item) as ContextItem,
    triggerId: row.trigger_id,
    assignmentId: row.assignment_id,
    roleClaimedAt: row.role_claimed_at,
  }
}

export function updatePendingTicketInput(
  db: Db,
  ticketId: string,
  inputId: number,
  text: string,
): 'updated' | 'already_bound' | 'not_found' {
  const existing = getTicketInputById(db, ticketId, inputId)
  if (!existing) return 'not_found'
  if (existing.assignmentId !== null || existing.roleClaimedAt !== null) return 'already_bound'
  const nextItem: ContextItem = { ...existing.item, text }
  const res = db
    .prepare(
      'UPDATE input SET item = ? WHERE id = ? AND ticket_id = ? AND assignment_id IS NULL AND role_claimed_at IS NULL',
    )
    .run(JSON.stringify(nextItem), inputId, ticketId)
  if (Number(res.changes) > 0) return 'updated'
  const after = getTicketInputById(db, ticketId, inputId)
  return after ? 'already_bound' : 'not_found'
}

export function deletePendingTicketInput(
  db: Db,
  ticketId: string,
  inputId: number,
): 'deleted' | 'already_bound' | 'not_found' {
  const res = db
    .prepare(
      'DELETE FROM input WHERE id = ? AND ticket_id = ? AND assignment_id IS NULL AND role_claimed_at IS NULL',
    )
    .run(inputId, ticketId)
  if (Number(res.changes) > 0) return 'deleted'
  const after = getTicketInputById(db, ticketId, inputId)
  return after ? 'already_bound' : 'not_found'
}

export function hasHumanInputAfterAssignmentRowid(
  db: Db,
  ticketId: string,
  afterAssignmentRowid: number,
): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM input i JOIN trigger t ON t.id = i.trigger_id JOIN assignment a ON a.id = i.assignment_id WHERE i.ticket_id = ? AND json_extract(t.data, '$.actor.human') = 1 AND a.rowid > ?",
    )
    .get(ticketId, afterAssignmentRowid)
}

export function countHumanFollowupInputs(db: Db): number {
  const row = db
    .prepare(
      `SELECT COUNT(*) AS n
         FROM input i
         JOIN trigger tr ON tr.id = i.trigger_id
         JOIN ticket tk ON tk.id = i.ticket_id
        WHERE i.trigger_id IS NOT NULL
          AND json_extract(tr.data, '$.actor.human') = 1
          AND i.trigger_id != COALESCE(json_extract(tk.mandate, '$.triggerId'), '')`,
    )
    .get() as { n: number } | undefined
  return row?.n ?? 0
}

export function hasTriggeredInputAfterAssignmentRowid(
  db: Db,
  ticketId: string,
  afterAssignmentRowid: number,
): boolean {
  return !!db
    .prepare(
      'SELECT 1 FROM input i JOIN assignment a ON a.id = i.assignment_id WHERE a.ticket_id = ? AND a.rowid > ? AND i.trigger_id IS NOT NULL',
    )
    .get(ticketId, afterAssignmentRowid)
}

export function listTicketDependencies(db: Db, ticketId: string): string[] {
  const rows = db
    .prepare('SELECT depends_on FROM ticket_dep WHERE ticket_id = ? ORDER BY depends_on')
    .all(ticketId) as unknown as { depends_on: string }[]
  return rows.map((r) => r.depends_on)
}

export function listBlockedByTicket(db: Db, ticketId: string): string[] {
  const rows = db
    .prepare('SELECT ticket_id FROM ticket_dep WHERE depends_on = ? ORDER BY ticket_id')
    .all(ticketId) as unknown as { ticket_id: string }[]
  return rows.map((r) => r.ticket_id)
}

export function listUnmetTicketDependencies(db: Db, ticketId: string): string[] {
  const rows = db
    .prepare(
      `SELECT d.depends_on
       FROM ticket_dep d
       JOIN ticket t ON t.id = d.depends_on
       WHERE d.ticket_id = ? AND t.ended IS NULL AND t.archived IS NULL
       ORDER BY d.depends_on`,
    )
    .all(ticketId) as unknown as { depends_on: string }[]
  return rows.map((r) => r.depends_on)
}

export interface TicketDependencyGraph {
  dependsOn: Map<string, string[]>
  blocks: Map<string, string[]>
  unmet: Map<string, string[]>
}

export function listTicketDependencyGraph(db: Db): TicketDependencyGraph {
  const rows = db
    .prepare(
      `SELECT d.ticket_id,
              d.depends_on,
              (t.id IS NOT NULL AND t.ended IS NULL AND t.archived IS NULL) AS dep_unmet
         FROM ticket_dep d
         LEFT JOIN ticket t ON t.id = d.depends_on
        ORDER BY d.ticket_id, d.depends_on`,
    )
    .all() as unknown as { ticket_id: string; depends_on: string; dep_unmet: number }[]
  const dependsOn = new Map<string, string[]>()
  const blocks = new Map<string, string[]>()
  const unmet = new Map<string, string[]>()
  for (const r of rows) {
    let deps = dependsOn.get(r.ticket_id)
    if (!deps) {
      deps = []
      dependsOn.set(r.ticket_id, deps)
    }
    deps.push(r.depends_on)

    let blocked = blocks.get(r.depends_on)
    if (!blocked) {
      blocked = []
      blocks.set(r.depends_on, blocked)
    }
    blocked.push(r.ticket_id)

    if (r.dep_unmet) {
      let unmetList = unmet.get(r.ticket_id)
      if (!unmetList) {
        unmetList = []
        unmet.set(r.ticket_id, unmetList)
      }
      unmetList.push(r.depends_on)
    }
  }
  return { dependsOn, blocks, unmet }
}

export function detectTicketDependencyCycle(
  db: Db,
  ticketId: string,
  candidateDependsOn: string[],
): boolean {
  if (candidateDependsOn.includes(ticketId)) return true
  const visited = new Set<string>()
  const stack = [...candidateDependsOn]
  const stmt = db.prepare('SELECT depends_on FROM ticket_dep WHERE ticket_id = ?')
  while (stack.length > 0) {
    const cur = stack.pop()!
    if (cur === ticketId) return true
    if (visited.has(cur)) continue
    visited.add(cur)
    const rows = stmt.all(cur) as unknown as { depends_on: string }[]
    for (const r of rows) {
      if (r.depends_on === ticketId) return true
      if (!visited.has(r.depends_on)) stack.push(r.depends_on)
    }
  }
  return false
}

export function replaceTicketDependencies(
  db: Db,
  ticketId: string,
  dependsOn: string[],
  createdAt: number,
): void {
  db.prepare('DELETE FROM ticket_dep WHERE ticket_id = ?').run(ticketId)
  if (dependsOn.length === 0) return
  const ins = db.prepare(
    'INSERT INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, ?)',
  )
  for (const depId of dependsOn) {
    ins.run(ticketId, depId, createdAt)
  }
}

export function addTicketDependenciesIfExist(
  db: Db,
  ticketId: string,
  candidateDependsOn: string[],
  createdAt: number,
): string[] {
  if (candidateDependsOn.length === 0) return []
  const existsStmt = db.prepare('SELECT 1 FROM ticket WHERE id = ?')
  const insDep = db.prepare(
    'INSERT OR IGNORE INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, ?)',
  )
  const validDeps: string[] = []
  for (const depId of candidateDependsOn) {
    if (existsStmt.get(depId)) {
      insDep.run(ticketId, depId, createdAt)
      validDeps.push(depId)
    }
  }
  return validDeps
}

export interface TicketInspectRow {
  id: string
  shortName: string
  placement: string | null
  follows: string
  ended: string | null
  archived: string | null
  planId: number | null
  planStepId: number | null
  createdAt: number
  longLived: boolean
}

type RawInspectTicketRow = {
  id: string
  short_name: string
  placement: string | null
  follows: string
  ended: string | null
  archived: string | null
  plan_id: number | null
  plan_step_id: number | null
  created_at: number
  long_lived: string | null
}

function mapInspectTicketRow(r: RawInspectTicketRow): TicketInspectRow {
  return {
    id: r.id,
    shortName: r.short_name,
    placement: r.placement,
    follows: r.follows,
    ended: r.ended,
    archived: r.archived,
    planId: r.plan_id,
    planStepId: r.plan_step_id,
    createdAt: r.created_at,
    longLived: Boolean(r.long_lived),
  }
}

export function listArchivedTicketIds(db: Db, ticketIds: readonly string[]): Set<string> {
  const archived = new Set<string>()
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    const rows = db
      .prepare(`SELECT id FROM ticket WHERE id IN (${placeholders}) AND archived IS NOT NULL`)
      .all(...chunk) as unknown as { id: string }[]
    for (const r of rows) {
      archived.add(r.id)
    }
  })
  return archived
}

export function getTicketShortName(db: Db, ticketId: string): string | undefined {
  const row = db.prepare('SELECT short_name FROM ticket WHERE id = ?').get(ticketId) as
    | { short_name: string }
    | undefined
  return row?.short_name
}

export function listTicketShortNamesByIds(
  db: Db,
  ticketIds: readonly string[],
): Map<string, string> {
  const unique = [...new Set(ticketIds.filter(Boolean))]
  const out = new Map<string, string>()
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(`SELECT id, short_name FROM ticket WHERE id IN (${placeholders})`)
      .all(...chunk) as unknown as { id: string; short_name: string }[]
    for (const r of rows) {
      out.set(r.id, r.short_name)
    }
  }
  return out
}

export function getTicketCounts(db: Db): { total: number; archived: number; ended: number } {
  const total = (db.prepare('SELECT COUNT(*) AS n FROM ticket').get() as { n: number }).n
  const archived = (
    db.prepare('SELECT COUNT(*) AS n FROM ticket WHERE archived IS NOT NULL').get() as { n: number }
  ).n
  const ended = (
    db
      .prepare('SELECT COUNT(*) AS n FROM ticket WHERE ended IS NOT NULL AND archived IS NULL')
      .get() as { n: number }
  ).n
  return { total, archived, ended }
}

export function isTicketLongLived(db: Db, ticketId: string): boolean {
  const row = db
    .prepare("SELECT json_extract(mandate, '$.longLived') AS l FROM ticket WHERE id = ?")
    .get(ticketId) as { l: string | null } | undefined
  return !!row?.l
}

export type TicketLifecycleScope = 'all' | 'non_archived' | 'live' | 'ended' | 'archived' | 'closed'

const TICKET_INSPECT_SELECT =
  "SELECT id, short_name, placement, follows, ended, archived, plan_id, plan_step_id, created_at, json_extract(mandate, '$.longLived') AS long_lived FROM ticket"

export interface TicketBoardSummaryPreload {
  activityMap: Map<string, { latest: ActivityView; count: number }>
  latestAssignments: Map<string, LatestAssignmentSummary>
  maxJournalAt: Map<string, number>
  latestStartedAssignees: Map<string, { assigneeJson: string; kind: string }>
  titles: Map<string, string>
  titleFetchedIds: Set<string>
  todoCounts: Map<string, { open: number; total: number }>
}

type RawTicketBoardTuple = [
  id: string,
  shortName: string,
  placement: string | null,
  follows: string,
  ended: string | null,
  archived: string | null,
  planId: number | null,
  planStepId: number | null,
  createdAt: number,
  longLived: string | null,
  activityCount: number | null,
  latestActivityId: number | null,
  latestActivityAssignmentId: string | null,
  latestActivityKind: string | null,
  latestActivityText: string | null,
  latestActivityMeta: string | null,
  latestActivityAt: number | null,
  latestAssignmentId: string | null,
  latestAssignmentStatus: string | null,
  latestAssignmentRole: string | null,
  latestAssignmentEndedReason: string | null,
  latestAssignmentFailure: string | null,
  latestAssignmentCreatedAt: number | null,
  maxJournalAt: number | null,
  latestStartedJournalSeq: number | null,
  startedAssignee: string | null,
  startedAssigneeKind: string | null,
  ticketTitle: string | null,
  todoTotal: number | null,
  todoOpen: number | null,
]

const TICKET_BOARD_SELECT = `SELECT
  t.id,
  t.short_name,
  t.placement,
  t.follows,
  t.ended,
  t.archived,
  t.plan_id,
  t.plan_step_id,
  t.created_at,
  json_extract(t.mandate, '$.longLived') AS long_lived,
  s.activity_count,
  a.id AS latest_activity_id,
  a.assignment_id AS latest_activity_assignment_id,
  a.kind AS latest_activity_kind,
  a.text AS latest_activity_text,
  a.meta AS latest_activity_meta,
  a.at AS latest_activity_at,
  asg.id AS latest_assignment_id,
  asg.status AS latest_assignment_status,
  asg.role AS latest_assignment_role,
  asg.ended_reason AS latest_assignment_ended_reason,
  asg.failure AS latest_assignment_failure,
  asg.created_at AS latest_assignment_created_at,
  s.max_journal_at,
  s.latest_started_journal_seq,
  json_extract(j.data, '$.assignee') AS started_assignee,
  jasg.role AS started_assignee_kind,
  hs_title.value AS ticket_title,
  td.todo_total,
  td.todo_open
FROM ticket t
LEFT JOIN ticket_summary s ON s.ticket_id = t.id
LEFT JOIN activity a ON a.id = s.latest_activity_id
LEFT JOIN assignment asg ON asg.id = s.latest_assignment_id
LEFT JOIN journal j ON j.seq = s.latest_started_journal_seq
LEFT JOIN assignment jasg ON jasg.id = j.assignment_id
LEFT JOIN hub_state hs_title ON hs_title.key = 'ticket_title:' || t.id
LEFT JOIN (
  SELECT ticket_id,
         COUNT(*) AS todo_total,
         SUM(CASE WHEN status != 'completed' THEN 1 ELSE 0 END) AS todo_open
    FROM ticket_todo
   GROUP BY ticket_id
) td ON td.ticket_id = t.id`

function ticketLifecycleWhere(scope: TicketLifecycleScope, alias = ''): string {
  const col = (name: string) => (alias ? `${alias}.${name}` : name)
  if (scope === 'non_archived') return ` WHERE ${col('archived')} IS NULL`
  if (scope === 'live') return ` WHERE ${col('ended')} IS NULL AND ${col('archived')} IS NULL`
  if (scope === 'ended') return ` WHERE ${col('ended')} IS NOT NULL AND ${col('archived')} IS NULL`
  if (scope === 'archived') return ` WHERE ${col('archived')} IS NOT NULL`
  if (scope === 'closed')
    return ` WHERE ${col('archived')} IS NOT NULL OR ${col('ended')} IS NOT NULL`
  return ''
}

const TICKET_BOARD_SQL_BY_SCOPE: Record<TicketLifecycleScope, string> = {
  all: `${TICKET_BOARD_SELECT} ORDER BY t.created_at, t.id`,
  non_archived: `${TICKET_BOARD_SELECT}${ticketLifecycleWhere('non_archived', 't')} ORDER BY t.created_at, t.id`,
  live: `${TICKET_BOARD_SELECT}${ticketLifecycleWhere('live', 't')} ORDER BY t.created_at, t.id`,
  ended: `${TICKET_BOARD_SELECT}${ticketLifecycleWhere('ended', 't')} ORDER BY t.created_at, t.id`,
  archived: `${TICKET_BOARD_SELECT}${ticketLifecycleWhere('archived', 't')} ORDER BY t.created_at, t.id`,
  closed: `${TICKET_BOARD_SELECT}${ticketLifecycleWhere('closed', 't')} ORDER BY t.created_at, t.id`,
}

export function listTicketBoardRowsByLifecycle(
  db: Db,
  scope: TicketLifecycleScope,
): { rows: TicketInspectRow[]; boardSummary?: TicketBoardSummaryPreload } {
  try {
    const stmt = db.prepare(TICKET_BOARD_SQL_BY_SCOPE[scope])
    stmt.setReturnArrays(true)
    const rawRows = stmt.all() as unknown as RawTicketBoardTuple[]
    const rows: TicketInspectRow[] = new Array<TicketInspectRow>(rawRows.length)
    const activityMap = new Map<string, { latest: ActivityView; count: number }>()
    const latestAssignments = new Map<string, LatestAssignmentSummary>()
    const maxJournalAt = new Map<string, number>()
    const latestStartedAssignees = new Map<string, { assigneeJson: string; kind: string }>()
    const titles = new Map<string, string>()
    const titleFetchedIds = new Set<string>()
    const todoCounts = new Map<string, { open: number; total: number }>()

    for (let i = 0; i < rawRows.length; i++) {
      const r = rawRows[i]!
      const id = r[0]
      rows[i] = {
        id,
        shortName: r[1],
        placement: r[2],
        follows: r[3],
        ended: r[4],
        archived: r[5],
        planId: r[6],
        planStepId: r[7],
        createdAt: r[8],
        longLived: Boolean(r[9]),
      }
      titleFetchedIds.add(id)
      const ticketTitle = r[27]
      if (ticketTitle !== null) {
        titles.set(id, ticketTitle)
      }
      const actCount = r[10]
      const actId = r[11]
      const actAsgId = r[12]
      const actKind = r[13]
      const actText = r[14]
      const actAt = r[16]
      if (
        actId !== null &&
        actAsgId !== null &&
        actKind !== null &&
        actText !== null &&
        actAt !== null &&
        actCount !== null
      ) {
        activityMap.set(id, {
          latest: mapSlimActivitySummary({
            id: actId,
            assignment_id: actAsgId,
            kind: actKind,
            text: actText,
            meta: r[15],
            at: actAt,
          }),
          count: actCount,
        })
      }
      const asgId = r[17]
      const asgStatus = r[18]
      const asgRole = r[19]
      const asgCreatedAt = r[22]
      if (asgId !== null && asgStatus !== null && asgRole !== null && asgCreatedAt !== null) {
        latestAssignments.set(id, {
          id: asgId,
          status: asgStatus,
          role: asgRole,
          endedReason: r[20],
          failure: r[21],
          createdAt: asgCreatedAt,
        })
      }
      const maxAt = r[23]
      if (typeof maxAt === 'number') {
        maxJournalAt.set(id, maxAt)
      }
      if (r[24] !== null) {
        const startedAssignee = r[25]
        const startedKind = r[26]
        if (startedAssignee !== null && startedKind !== null) {
          latestStartedAssignees.set(id, {
            assigneeJson: startedAssignee,
            kind: startedKind,
          })
        } else {
          // Rare edge case: latest assignment.started references a missing assignment row.
          const fallback = getLatestStartedAssignee(db, id)
          if (fallback) latestStartedAssignees.set(id, fallback)
        }
      }
      const todoTotal = r[28]
      if (typeof todoTotal === 'number' && todoTotal > 0) {
        todoCounts.set(id, {
          total: Number(todoTotal),
          open: Number(r[29] ?? 0),
        })
      }
    }

    return {
      rows,
      boardSummary: {
        activityMap,
        latestAssignments,
        maxJournalAt,
        latestStartedAssignees,
        titles,
        titleFetchedIds,
        todoCounts,
      },
    }
  } catch (err) {
    if (!isMissingTicketSummaryJournalColsError(db, err)) throw err
    return { rows: listTicketInspectRowsByLifecycle(db, scope) }
  }
}

export function listTicketInspectRowsByLifecycle(
  db: Db,
  scope: TicketLifecycleScope,
): TicketInspectRow[] {
  const where = ticketLifecycleWhere(scope)
  const rows = db
    .prepare(`${TICKET_INSPECT_SELECT}${where} ORDER BY created_at, id`)
    .all() as unknown as RawInspectTicketRow[]
  return rows.map(mapInspectTicketRow)
}

export function getTicketInspectRow(db: Db, ticketId: string): TicketInspectRow | undefined {
  const row = db
    .prepare(
      "SELECT id, short_name, placement, follows, ended, archived, plan_id, plan_step_id, created_at, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE id = ?",
    )
    .get(ticketId) as RawInspectTicketRow | undefined
  return row ? mapInspectTicketRow(row) : undefined
}

export function listTicketInspectRowsByIds(
  db: Db,
  ticketIds: readonly string[],
): TicketInspectRow[] {
  const out: TicketInspectRow[] = []
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT id, short_name, placement, follows, ended, archived, plan_id, plan_step_id, created_at, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE id IN (${placeholders})`,
      )
      .all(...chunk) as unknown as RawInspectTicketRow[]
    for (const r of rows) out.push(mapInspectTicketRow(r))
  })
  return out
}

export interface ExternalIssueTicketRow {
  id: string
  shortName: string
  placement: string | null
  ended: string | null
  archived: string | null
  longLived: boolean
}

export function listNonArchivedExternalIssueTicketRows(
  db: Db,
  initiator?: string,
): ExternalIssueTicketRow[] {
  const scopedInitiator = initiator !== undefined ? initiator.trim() : undefined
  if (scopedInitiator !== undefined && !scopedInitiator) return []
  const baseSql =
    "SELECT id, short_name, placement, ended, archived, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE archived IS NULL AND placement IS NOT NULL AND json_valid(placement) AND json_extract(placement, '$.externalIssue') IS NOT NULL"
  const rows = scopedInitiator
    ? (db
        .prepare(`${baseSql} AND ${TICKET_INITIATOR_MATCH_SQL} ORDER BY created_at, id`)
        .all(scopedInitiator) as unknown as {
        id: string
        short_name: string
        placement: string | null
        ended: string | null
        archived: string | null
        long_lived: string | null
      }[])
    : (db.prepare(`${baseSql} ORDER BY created_at, id`).all() as unknown as {
        id: string
        short_name: string
        placement: string | null
        ended: string | null
        archived: string | null
        long_lived: string | null
      }[])
  return rows.map((r) => ({
    id: r.id,
    shortName: r.short_name,
    placement: r.placement,
    ended: r.ended,
    archived: r.archived,
    longLived: Boolean(r.long_lived),
  }))
}

export interface LiveTicketPhaseRow {
  id: string
  shortName: string
  placement: string | null
  ended: string | null
  archived: string | null
  longLived: boolean
}

export function listLiveTicketPhaseRows(db: Db): LiveTicketPhaseRow[] {
  const rows = db
    .prepare(
      "SELECT id, short_name, placement, ended, archived, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE ended IS NULL AND archived IS NULL ORDER BY created_at, id",
    )
    .all() as unknown as {
    id: string
    short_name: string
    placement: string | null
    ended: string | null
    archived: string | null
    long_lived: string | null
  }[]
  return rows.map((r) => ({
    id: r.id,
    shortName: r.short_name,
    placement: r.placement,
    ended: r.ended,
    archived: r.archived,
    longLived: Boolean(r.long_lived),
  }))
}

export function listTicketPhaseMetaByIds(
  db: Db,
  ticketIds: readonly string[],
): Map<string, { placement: string | null; longLived: boolean }> {
  const unique = [...new Set(ticketIds.filter(Boolean))]
  const out = new Map<string, { placement: string | null; longLived: boolean }>()
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(
        `SELECT id, placement, json_extract(mandate, '$.longLived') AS long_lived FROM ticket WHERE id IN (${placeholders})`,
      )
      .all(...chunk) as unknown as {
      id: string
      placement: string | null
      long_lived: string | null
    }[]
    for (const r of rows) {
      out.set(r.id, { placement: r.placement, longLived: Boolean(r.long_lived) })
    }
  }
  return out
}

export interface TicketCardSnapshot {
  shortName: string
  phase: string | null
  placement: string | null
  planId: number | null
  planStepId: number | null
  ended: string | null
  archived: string | null
}

export function getTicketCardSnapshot(db: Db, ticketId: string): TicketCardSnapshot | undefined {
  const row = db
    .prepare(
      'SELECT short_name, phase, placement, plan_id, plan_step_id, ended, archived FROM ticket WHERE id = ?',
    )
    .get(ticketId) as
    | {
        short_name: string
        phase: string | null
        placement: string | null
        plan_id: number | null
        plan_step_id: number | null
        ended: string | null
        archived: string | null
      }
    | undefined
  if (!row) return undefined
  return {
    shortName: row.short_name,
    phase: row.phase,
    placement: row.placement,
    planId: row.plan_id,
    planStepId: row.plan_step_id,
    ended: row.ended,
    archived: row.archived,
  }
}

export function listTicketCardSnapshotsByIds(
  db: Db,
  ticketIds: readonly string[],
): Map<string, TicketCardSnapshot> {
  const out = new Map<string, TicketCardSnapshot>()
  forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT id, short_name, phase, placement, plan_id, plan_step_id, ended, archived FROM ticket WHERE id IN (${placeholders})`,
      )
      .all(...chunk) as unknown as {
      id: string
      short_name: string
      phase: string | null
      placement: string | null
      plan_id: number | null
      plan_step_id: number | null
      ended: string | null
      archived: string | null
    }[]
    for (const row of rows) {
      out.set(row.id, {
        shortName: row.short_name,
        phase: row.phase,
        placement: row.placement,
        planId: row.plan_id,
        planStepId: row.plan_step_id,
        ended: row.ended,
        archived: row.archived,
      })
    }
  })
  return out
}

export function getTicketPlanId(db: Db, ticketId: string): number | undefined {
  const row = db.prepare('SELECT plan_id FROM ticket WHERE id = ?').get(ticketId) as
    | { plan_id: number | null }
    | undefined
  return typeof row?.plan_id === 'number' ? row.plan_id : undefined
}

export function getTicketMandateAndCreatedAt(
  db: Db,
  ticketId: string,
): { mandate: string; createdAt: number } | undefined {
  const row = db.prepare('SELECT mandate, created_at FROM ticket WHERE id = ?').get(ticketId) as
    | { mandate: string; created_at: number }
    | undefined
  return row ? { mandate: row.mandate, createdAt: row.created_at } : undefined
}

export function getPlanExecutionTicketCounts(
  db: Db,
  planId: number,
  planningTicketId: string | null,
): { total: number; completed: number } {
  const row = db
    .prepare(
      `SELECT COUNT(*) AS total,
              SUM(CASE WHEN ended IS NOT NULL OR archived IS NOT NULL THEN 1 ELSE 0 END) AS completed
         FROM ticket
        WHERE plan_id = ? AND (? IS NULL OR id != ?)`,
    )
    .get(planId, planningTicketId, planningTicketId) as
    | { total: number; completed: number | null }
    | undefined
  return { total: row?.total ?? 0, completed: Number(row?.completed ?? 0) }
}

export function listPlanExecutionTicketCountsByPlans(
  db: Db,
  planIds: readonly number[],
): Map<number, { total: number; completed: number }> {
  const out = new Map<number, { total: number; completed: number }>()
  forEachPositiveIntIdChunk(planIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT t.plan_id,
                COUNT(*) AS total,
                SUM(CASE WHEN t.ended IS NOT NULL OR t.archived IS NOT NULL THEN 1 ELSE 0 END) AS completed
           FROM ticket t
           JOIN plan p ON p.id = t.plan_id
          WHERE t.plan_id IN (${placeholders})
            AND (p.planning_ticket_id IS NULL OR t.id != p.planning_ticket_id)
          GROUP BY t.plan_id`,
      )
      .all(...chunk) as unknown as { plan_id: number; total: number; completed: number | null }[]
    for (const r of rows) {
      out.set(r.plan_id, { total: r.total ?? 0, completed: Number(r.completed ?? 0) })
    }
  })
  return out
}

export function listClientSubscribedThreads(
  db: Db,
  ticketId: string,
  opts?: { excludeMain?: boolean },
): string[] {
  const sql = opts?.excludeMain
    ? "SELECT thread_id FROM subscription WHERE ticket_id = ? AND (thread_id LIKE 'cli:%' OR thread_id LIKE 'gui:%') AND thread_id != 'gui:main' ORDER BY rowid"
    : "SELECT thread_id FROM subscription WHERE ticket_id = ? AND (thread_id LIKE 'gui:%' OR thread_id LIKE 'cli:%') ORDER BY rowid"
  const rows = db.prepare(sql).all(ticketId) as unknown as { thread_id: string }[]
  return rows.map((r) => r.thread_id)
}

export function getFirstTicketInputSummary(
  db: Db,
  ticketId: string,
): { title: string | null; text: string | null } | undefined {
  const row = db
    .prepare(
      "SELECT json_extract(item, '$.title') AS title, json_extract(item, '$.text') AS text FROM input WHERE ticket_id = ? ORDER BY id LIMIT 1",
    )
    .get(ticketId) as { title: string | null; text: string | null } | undefined
  return row ? { title: row.title, text: row.text } : undefined
}

export function listFirstTicketInputSummaries(
  db: Db,
  ticketIds?: readonly string[],
): Map<string, { title: string | null; text: string | null }> {
  type RawInputRow = { ticket_id: string; title: string | null; text: string | null }
  const out = new Map<string, { title: string | null; text: string | null }>()
  if (ticketIds !== undefined) {
    forEachStringIdChunk(ticketIds, (chunk, placeholders) => {
      const rows = db
        .prepare(
          `SELECT i.ticket_id,
                  json_extract(i.item, '$.title') AS title,
                  json_extract(i.item, '$.text') AS text
             FROM input i
             JOIN (
               SELECT ticket_id, MIN(id) AS min_id
                 FROM input
                WHERE ticket_id IN (${placeholders})
                GROUP BY ticket_id
             ) first_in ON first_in.min_id = i.id`,
        )
        .all(...chunk) as unknown as RawInputRow[]
      for (const r of rows) {
        out.set(r.ticket_id, { title: r.title, text: r.text })
      }
    })
    return out
  }
  const rows = db
    .prepare(
      `SELECT i.ticket_id,
              json_extract(i.item, '$.title') AS title,
              json_extract(i.item, '$.text') AS text
         FROM input i
         JOIN (
           SELECT ticket_id, MIN(id) AS min_id
             FROM input
            GROUP BY ticket_id
         ) first_in ON first_in.min_id = i.id`,
    )
    .all() as unknown as RawInputRow[]
  for (const r of rows) {
    out.set(r.ticket_id, { title: r.title, text: r.text })
  }
  return out
}

export function listTicketInputsWithTriggers(
  db: Db,
  ticketId: string,
  afterId?: number,
  opts?: { limit?: number; excludeImages?: boolean },
): {
  id: number
  item: ContextItem
  assignmentId: string | null
  roleClaimedAt: number | null
  receivedAt: number | null
  triggerData: string | null
  imageCount?: number
}[] {
  const hasLimit = typeof opts?.limit === 'number' && Number.isFinite(opts.limit) && opts.limit > 0
  const limitClause = hasLimit ? ' LIMIT ?' : ''
  const limitParam = hasLimit ? [Math.floor(opts.limit!)] : []
  const triggerSelect = opts?.excludeImages
    ? "NULL AS trigger_data, CASE WHEN json_type(t.data, '$.meta.images') = 'array' THEN json_array_length(json_extract(t.data, '$.meta.images')) ELSE 0 END AS image_count"
    : 't.data AS trigger_data, 0 AS image_count'
  const rows = (afterId !== undefined
    ? db
        .prepare(
          `SELECT i.id, i.item, i.assignment_id, i.role_claimed_at, t.received_at, ${triggerSelect} FROM input i LEFT JOIN trigger t ON t.id = i.trigger_id WHERE i.ticket_id = ? AND i.id > ? ORDER BY i.id${limitClause}`,
        )
        .all(ticketId, afterId, ...limitParam)
    : db
        .prepare(
          `SELECT i.id, i.item, i.assignment_id, i.role_claimed_at, t.received_at, ${triggerSelect} FROM input i LEFT JOIN trigger t ON t.id = i.trigger_id WHERE i.ticket_id = ? ORDER BY i.id${limitClause}`,
        )
        .all(ticketId, ...limitParam)) as unknown as {
    id: number
    item: string
    assignment_id: string | null
    role_claimed_at: number | null
    received_at: number | null
    trigger_data: string | null
    image_count: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    item: JSON.parse(r.item) as ContextItem,
    assignmentId: r.assignment_id,
    roleClaimedAt: r.role_claimed_at,
    receivedAt: r.received_at,
    triggerData: r.trigger_data,
    ...(r.image_count > 0 ? { imageCount: r.image_count } : {}),
  }))
}

export function getMaxTicketInputReceivedAt(
  db: Db,
  ticketId: string,
  upToId: number,
  originTriggerId?: string,
): number | null {
  const inputMax = db
    .prepare(
      'SELECT MAX(t.received_at) AS max_at FROM input i JOIN trigger t ON t.id = i.trigger_id WHERE i.ticket_id = ? AND i.id <= ?',
    )
    .get(ticketId, upToId) as { max_at: number | null } | undefined
  let maxAt = inputMax?.max_at ?? null
  if (originTriggerId) {
    const originRow = db
      .prepare('SELECT received_at FROM trigger WHERE id = ?')
      .get(originTriggerId) as { received_at: number | null } | undefined
    if (originRow?.received_at != null && (maxAt === null || originRow.received_at > maxAt)) {
      maxAt = originRow.received_at
    }
  }
  return maxAt
}

export function listRecentTicketInputs(
  db: Db,
  ticketId: string,
  limit: number,
): { id: number; item: string }[] {
  const rows = db
    .prepare('SELECT id, item FROM input WHERE ticket_id = ? ORDER BY id DESC LIMIT ?')
    .all(ticketId, limit) as unknown as { id: number; item: string }[]
  return rows.reverse().map((r) => ({ id: r.id, item: r.item }))
}

export function listTicketInputTriggerIds(db: Db, ticketId: string): string[] {
  const rows = db
    .prepare('SELECT trigger_id FROM input WHERE ticket_id = ? AND trigger_id IS NOT NULL')
    .all(ticketId) as unknown as { trigger_id: string }[]
  return rows.map((r) => r.trigger_id)
}

export function listTicketIdsByInputTriggers(
  db: Db,
  triggerIds: readonly string[],
): Map<string, string> {
  const out = new Map<string, string>()
  forEachStringIdChunk(triggerIds, (chunk, placeholders) => {
    const rows = db
      .prepare(
        `SELECT trigger_id, ticket_id FROM input WHERE trigger_id IN (${placeholders}) ORDER BY id ASC`,
      )
      .all(...chunk) as unknown as { trigger_id: string; ticket_id: string }[]
    for (const r of rows) {
      if (!out.has(r.trigger_id)) out.set(r.trigger_id, r.ticket_id)
    }
  })
  return out
}

export function listLatestTicketIdsByInputAuthorTextPairs(
  db: Db,
  pairs: readonly ActorTextPair[],
): Map<string, string> {
  const out = new Map<string, string>()
  const bestIdByKey = new Map<string, number>()
  forEachActorTextPairChunk(pairs, (_chunk, valuesSql, params) => {
    const rows = db
      .prepare(
        `WITH pairs(author, text) AS (VALUES ${valuesSql})
         SELECT pairs.author, pairs.text, input.ticket_id, input.id
           FROM pairs
           JOIN input
             ON json_extract(input.item, '$.author') = pairs.author
            AND json_extract(input.item, '$.text') = pairs.text`,
      )
      .all(...params) as unknown as {
      author: string
      text: string
      ticket_id: string
      id: number
    }[]
    for (const r of rows) {
      const key = actorTextPairKey(r.author, r.text)
      const prevId = bestIdByKey.get(key)
      if (prevId === undefined || r.id > prevId) {
        bestIdByKey.set(key, r.id)
        out.set(key, r.ticket_id)
      }
    }
  })
  return out
}

export function findTicketIdByInputAuthorText(
  db: Db,
  author: string,
  text: string,
): string | undefined {
  const row = db
    .prepare(
      "SELECT ticket_id FROM input WHERE json_extract(item, '$.author') = ? AND json_extract(item, '$.text') = ? ORDER BY id DESC LIMIT 1",
    )
    .get(author, text) as { ticket_id: string } | undefined
  return row?.ticket_id
}

export function getTicketScopeRow(
  db: Db,
  ticketId: string,
):
  | {
      id: string
      shortName: string
      planId: number | null
      planStepId: number | null
      ended: string | null
      archived: string | null
      placement: string | null
    }
  | undefined {
  const row = db
    .prepare(
      'SELECT id, short_name, plan_id, plan_step_id, ended, archived, placement FROM ticket WHERE id = ?',
    )
    .get(ticketId) as
    | {
        id: string
        short_name: string
        plan_id: number | null
        plan_step_id: number | null
        ended: string | null
        archived: string | null
        placement: string | null
      }
    | undefined
  if (!row) return undefined
  return {
    id: row.id,
    shortName: row.short_name,
    planId: row.plan_id,
    planStepId: row.plan_step_id,
    ended: row.ended,
    archived: row.archived,
    placement: row.placement,
  }
}

export function insertTicketDependenciesIgnore(
  db: Db,
  ticketId: string,
  dependsOn: readonly string[],
  createdAt: number,
): void {
  if (dependsOn.length === 0) return
  const stmt = db.prepare(
    'INSERT OR IGNORE INTO ticket_dep (ticket_id, depends_on, created_at) VALUES (?, ?, ?)',
  )
  for (const depId of dependsOn) {
    stmt.run(ticketId, depId, createdAt)
  }
}

export function bindPendingInputsToAssignment(
  db: Db,
  ticketId: string,
  assignmentId: string,
): void {
  db.prepare(
    'UPDATE input SET assignment_id = ? WHERE ticket_id = ? AND assignment_id IS NULL',
  ).run(assignmentId, ticketId)
}

export function getTicketForRoleContext(
  db: Db,
  ticketId: string,
): { id: string; shortName: string; mandate: string; placement: string | null } | undefined {
  const row = db
    .prepare('SELECT id, short_name, mandate, placement FROM ticket WHERE id = ?')
    .get(ticketId) as
    | { id: string; short_name: string; mandate: string; placement: string | null }
    | undefined
  if (!row) return undefined
  return { id: row.id, shortName: row.short_name, mandate: row.mandate, placement: row.placement }
}

export function listAllTicketInputs(
  db: Db,
  ticketId: string,
): { id: number; item: ContextItem; triggerId: string | null }[] {
  const rows = db
    .prepare('SELECT id, item, trigger_id FROM input WHERE ticket_id = ? ORDER BY id')
    .all(ticketId) as unknown as { id: number; item: string; trigger_id: string | null }[]
  return rows.map((r) => ({
    id: r.id,
    item: JSON.parse(r.item) as ContextItem,
    triggerId: r.trigger_id,
  }))
}

export function getLatestTicketInput(
  db: Db,
  ticketId: string,
): { id: number; item: ContextItem; triggerId: string | null } | undefined {
  const row = db
    .prepare('SELECT id, item, trigger_id FROM input WHERE ticket_id = ? ORDER BY id DESC LIMIT 1')
    .get(ticketId) as { id: number; item: string; trigger_id: string | null } | undefined
  if (!row) return undefined
  return { id: row.id, item: JSON.parse(row.item) as ContextItem, triggerId: row.trigger_id }
}

export function updateTicketPlanAndPlacement(
  db: Db,
  ticketId: string,
  planId: number,
  placement: TicketPlacement,
): void {
  db.prepare('UPDATE ticket SET plan_id = ?, placement = ? WHERE id = ?').run(
    planId,
    JSON.stringify(placement),
    ticketId,
  )
}

export function listOpenSubscribedTickets(
  db: Db,
  threadId: string,
): { id: string; shortName: string; phase: string | null }[] {
  const rows = db
    .prepare(
      'SELECT t.id, t.short_name, t.phase FROM subscription s JOIN ticket t ON t.id = s.ticket_id WHERE s.thread_id = ? AND t.ended IS NULL',
    )
    .all(threadId) as unknown as { id: string; short_name: string; phase: string | null }[]
  return rows.map((r) => ({ id: r.id, shortName: r.short_name, phase: r.phase }))
}

export function isPlanModeTicket(db: Db, ticketId: string, planId: number): boolean {
  return !!db
    .prepare(
      "SELECT 1 FROM ticket WHERE id = ? AND plan_id = ? AND json_extract(placement, '$.mode') = 'plan'",
    )
    .get(ticketId, planId)
}

export function getPlanModeTicketLifecycle(
  db: Db,
  ticketId: string,
  planId: number,
): { id: string; ended: string | null; archived: string | null } | undefined {
  const row = db
    .prepare(
      "SELECT id, ended, archived FROM ticket WHERE id = ? AND plan_id = ? AND json_extract(placement, '$.mode') = 'plan'",
    )
    .get(ticketId, planId) as
    | { id: string; ended: string | null; archived: string | null }
    | undefined
  return row ? { id: row.id, ended: row.ended, archived: row.archived } : undefined
}

export function listRecentUnarchivedTicketsForInitiator(
  db: Db,
  initiator: string,
  limit: number,
): {
  id: string
  shortName: string
  mandate: string
  placement: string | null
  planId: number | null
  ended: string | null
  archived: string | null
  createdAt: number
  lastActiveAt: number
}[] {
  const rows = db
    .prepare(
      `SELECT t.id, t.short_name, t.mandate, t.placement, t.plan_id, t.ended, t.archived, t.created_at,
              COALESCE((SELECT MAX(j.at) FROM journal j WHERE j.ticket_id = t.id), t.created_at) AS last_active_at
         FROM ticket t
        WHERE t.archived IS NULL
          AND json_extract(t.placement, '$.initiator') = ?
        ORDER BY last_active_at DESC, t.created_at DESC, t.id DESC
        LIMIT ?`,
    )
    .all(initiator, limit) as unknown as {
    id: string
    short_name: string
    mandate: string
    placement: string | null
    plan_id: number | null
    ended: string | null
    archived: string | null
    created_at: number
    last_active_at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    shortName: r.short_name,
    mandate: r.mandate,
    placement: r.placement,
    planId: r.plan_id,
    ended: r.ended,
    archived: r.archived,
    createdAt: r.created_at,
    lastActiveAt: r.last_active_at,
  }))
}

export function getLatestHumanInputText(db: Db, ticketId: string): string | null | undefined {
  const row = db
    .prepare(
      `SELECT json_extract(i.item, '$.text') AS text
         FROM input i
         LEFT JOIN trigger tr ON tr.id = i.trigger_id
        WHERE i.ticket_id = ?
          AND (i.trigger_id IS NULL OR json_extract(tr.data, '$.actor.human') = 1)
          AND COALESCE(json_extract(i.item, '$.source'), '') != 'superagent'
        ORDER BY i.id DESC
        LIMIT 1`,
    )
    .get(ticketId) as { text: string | null } | undefined
  return row ? row.text : undefined
}

export function getPlanAllTicketCounts(
  db: Db,
  planId: number,
): { total: number; completed: number } {
  const row = db
    .prepare(
      `SELECT COUNT(*) AS total,
              SUM(CASE WHEN ended IS NOT NULL OR archived IS NOT NULL THEN 1 ELSE 0 END) AS completed
         FROM ticket
        WHERE plan_id = ?`,
    )
    .get(planId) as { total: number; completed: number | null } | undefined
  return { total: Number(row?.total ?? 0), completed: Number(row?.completed ?? 0) }
}

export function listPlanTickets(
  db: Db,
  planId: number,
  opts?: { excludeTicketId?: string | null; onlyLive?: boolean },
): {
  id: string
  shortName: string
  placement: string | null
  phase: string | null
  ended: string | null
  archived: string | null
  createdAt: number
}[] {
  const clauses = ['plan_id = ?']
  const params: (string | number | null)[] = [planId]
  if (opts?.onlyLive) {
    clauses.push('ended IS NULL', 'archived IS NULL')
  }
  if (opts && 'excludeTicketId' in opts) {
    clauses.push('(? IS NULL OR id != ?)')
    params.push(opts.excludeTicketId ?? null, opts.excludeTicketId ?? null)
  }
  const rows = db
    .prepare(
      `SELECT id, short_name, placement, phase, ended, archived, created_at
         FROM ticket
        WHERE ${clauses.join(' AND ')}
        ORDER BY created_at ASC, id ASC`,
    )
    .all(...params) as unknown as {
    id: string
    short_name: string
    placement: string | null
    phase: string | null
    ended: string | null
    archived: string | null
    created_at: number
  }[]
  return rows.map((r) => ({
    id: r.id,
    shortName: r.short_name,
    placement: r.placement,
    phase: r.phase,
    ended: r.ended,
    archived: r.archived,
    createdAt: r.created_at,
  }))
}

export function listPlanTicketsForPlans(
  db: Db,
  planIds: readonly number[],
): Map<
  number,
  {
    id: string
    shortName: string
    placement: string | null
    phase: string | null
    ended: string | null
    archived: string | null
    createdAt: number
  }[]
> {
  const unique = [...new Set(planIds.filter((id) => Number.isFinite(id)))]
  const out = new Map<
    number,
    {
      id: string
      shortName: string
      placement: string | null
      phase: string | null
      ended: string | null
      archived: string | null
      createdAt: number
    }[]
  >()
  if (unique.length === 0) return out
  for (let i = 0; i < unique.length; i += 500) {
    const chunk = unique.slice(i, i + 500)
    const placeholders = chunk.map(() => '?').join(', ')
    const rows = db
      .prepare(
        `SELECT plan_id, id, short_name, placement, phase, ended, archived, created_at
           FROM ticket
          WHERE plan_id IN (${placeholders})
          ORDER BY created_at ASC, id ASC`,
      )
      .all(...chunk) as unknown as {
      plan_id: number
      id: string
      short_name: string
      placement: string | null
      phase: string | null
      ended: string | null
      archived: string | null
      created_at: number
    }[]
    for (const r of rows) {
      let list = out.get(r.plan_id)
      if (!list) {
        list = []
        out.set(r.plan_id, list)
      }
      list.push({
        id: r.id,
        shortName: r.short_name,
        placement: r.placement,
        phase: r.phase,
        ended: r.ended,
        archived: r.archived,
        createdAt: r.created_at,
      })
    }
  }
  return out
}

export function hasActiveUnstoppedPlanExecutionTicket(
  db: Db,
  planId: number,
  planningTicketId: string | null,
): boolean {
  return !!db
    .prepare(
      `SELECT id FROM ticket
        WHERE plan_id = ?
          AND (? IS NULL OR id != ?)
          AND ended IS NULL AND archived IS NULL
          AND NOT EXISTS (SELECT 1 FROM hub_state WHERE key = 'ticket_stopped:' || ticket.id)
        LIMIT 1`,
    )
    .get(planId, planningTicketId, planningTicketId)
}

export function unlinkTicketsFromPlan(db: Db, planId: number): void {
  const linkedTickets = db
    .prepare(
      `SELECT id, placement FROM ticket
        WHERE plan_id = ?
           OR plan_step_id IN (SELECT id FROM plan_step WHERE plan_id = ?)`,
    )
    .all(planId, planId) as unknown as { id: string; placement: string | null }[]
  const upd = db.prepare(
    'UPDATE ticket SET plan_id = NULL, plan_step_id = NULL, placement = ? WHERE id = ?',
  )
  for (const t of linkedTickets) {
    let nextPlacement = t.placement
    if (t.placement) {
      try {
        const parsed = JSON.parse(t.placement) as Record<string, unknown>
        if (parsed && parsed.planId === planId) {
          delete parsed.planId
          nextPlacement = JSON.stringify(parsed)
        }
      } catch {
        // Leave malformed placement untouched.
      }
    }
    upd.run(nextPlacement, t.id)
  }
}
