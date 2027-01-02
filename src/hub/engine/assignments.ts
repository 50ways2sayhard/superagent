// Assignments (§7.2): creation, launch through the Executor, follow-ups, retries (§12), and
// restart reconciliation (§12 L4). Also the Runner → Hub event sink.
import {
  effectiveClaudePermissionCeiling,
  effectiveCodexSandboxCeiling,
  isPermissionModeWithinCeiling,
  isReadOnlyOverride,
  isReadOnlyTicket,
  isSandboxPolicyWithinCeiling,
  isSecretDataClass,
  type ClaudePermissionMode,
  type CodexSandboxPolicy,
  type ContextItem,
  type DebugMcpConfig,
  type ExecutorEvents,
  type Outcome,
  type RunSummary,
  type ThinkingLevel,
} from '../../protocol/assignment.ts'
import { appendConversation, buildTaskCard, planConversationScope } from '../store/conversation.ts'
import { fileContextItems } from '../shared/files.ts'
import { buildWorkerMemoryContext } from '../services/memory.ts'
import { findProjectByRef, projectWorkspaceOf } from '../shared/projects.ts'
import {
  getAssignmentForLaunch,
  getAssignmentStatusAndRole,
  getLastLaunchedProfile,
  getLatestAssignmentForRetry,
  getLatestTaskAssignmentPrompt,
  hasActiveAssignment,
  insertReport,
  listOpenAssignmentIds,
  listOrphanedPendingAssignmentIds,
  listRunningAssignments,
  markAssignmentAccepted,
  markAssignmentEnded,
  markAssignmentRunning,
  recordAssignmentActivity,
  settleRunningActivities,
} from '../repos/assignments.ts'
import {
  MAX_CHECKPOINTS_PER_TICKET,
  insertCheckpoint,
  pruneExcessCheckpoints,
  updateCheckpointFilesChanged,
  type CheckpointRow,
} from '../repos/checkpoints.ts'
import { reconcileAgentTodos } from '../repos/todos.ts'
import { schedulePrunedRefCleanup } from './checkpoints.ts'
import {
  cancelPendingEffectsForTicket,
  hasPendingRoleCardEffect,
  hasPendingRoleFollowupEffect,
  reclaimAllActiveEffectClaims,
} from '../repos/effects.ts'
import {
  deleteState,
  deleteStateByPrefix,
  deleteStates,
  getState,
  getStateJson,
  hasState,
  listStateByPrefix,
  setState,
  setStateJson,
} from '../repos/kv.ts'
import {
  addSubscription,
  bindInputsToAssignment,
  clearTicketArchived,
  deletePendingTicketInput,
  getTicketLifecycle,
  getTicketMandateRaw,
  getTicketPlacementRaw,
  insertTicketInput,
  listAutoArchiveCandidateIds,
  listPendingTicketInputs,
  reopenTicketRow,
  updatePendingTicketInput,
  updateTicketPlacement,
} from '../repos/tickets.ts'
import { clearSnoozeInTx } from '../services/snooze.ts'
import { tx } from '../store/db.ts'
import { getReviewCycleState } from '../store/ticket-flags.ts'
import { phaseOf } from '../store/ticket-phase.ts'
import {
  activeAssignment,
  createAssignment,
  latestDepth,
  runDepth,
  writerSession,
  type AssignmentCause,
} from './assignment-ops.ts'
import {
  BRANCH_SEED_KEY_PREFIX,
  archiveTicketRecord,
  assignmentTicket,
  enqueueEffect,
  enqueueReply,
  endTicket,
  liveTicket,
  loadTrigger,
  notePhase,
  ticketChannel,
  ticketPlacement,
  type Ctx,
  type TicketBranchSeed,
} from './context.ts'
import { clearDeferredStart, tryStartDeferredTicket } from './dependencies.ts'
import { getLatestCumulativeSessionCostUsd } from '../repos/journal.ts'
import { journal } from '../store/journal.ts'
import { place } from './placement.ts'
import { applyReport, startWrapUp } from './reports.ts'
import { clearTicketStalled, recordTicketErrorForStall } from './stall.ts'

export { activeAssignment, createAssignment, runDepth, writerSession, type AssignmentCause }

const NOTIFY_AFTER_ATTEMPTS = 3
const MAX_AGENT_ATTEMPTS = 10
const WORKER_SLOT_PREFIX = 'worker_slot:'
const WORKER_SLOT_WAIT_PREFIX = 'worker_slot_wait:'
const WORKER_SLOT_SEQ_KEY = 'worker_slot_wait_seq'

interface WorkerSlotEntry {
  assignmentId: string
  ticketId: string
  profileId?: string
  acquiredAt: number
}

interface WorkerSlotWaitEntry {
  assignmentId: string
  ticketId: string
  profileId?: string
  enqueuedAt: number
  seq: number
}

function listActiveWorkerSlots(c: Pick<Ctx, 'db'>, pruneStale = true): WorkerSlotEntry[] {
  const rows = listStateByPrefix(c.db, WORKER_SLOT_PREFIX)
  const active: WorkerSlotEntry[] = []
  const staleKeys: string[] = []
  for (const row of rows) {
    if (row.key.startsWith(WORKER_SLOT_WAIT_PREFIX)) continue
    let parsed: WorkerSlotEntry | null = null
    try {
      parsed = JSON.parse(row.value) as WorkerSlotEntry
    } catch {
      staleKeys.push(row.key)
      continue
    }
    if (!parsed?.assignmentId) {
      staleKeys.push(row.key)
      continue
    }
    const statusRow = getAssignmentStatusAndRole(c.db, parsed.assignmentId)
    if (!statusRow || statusRow.status === 'ended') {
      staleKeys.push(row.key)
      continue
    }
    active.push(parsed)
  }
  if (pruneStale && staleKeys.length > 0) {
    deleteStates(c.db, staleKeys)
  }
  return active
}

function isProfileSaturated(
  c: Pick<Ctx, 'executor'>,
  activeSlots: readonly WorkerSlotEntry[],
  profileId: string | undefined,
): boolean {
  if (!profileId) return false
  const prof = c.executor.profiles?.find((p) => p.id === profileId)
  const cap = prof?.maxConcurrent
  if (typeof cap !== 'number' || cap <= 0) return false
  let used = 0
  for (const s of activeSlots) {
    if (s.profileId === profileId) used += 1
  }
  return used >= cap
}

function slotBlockReason(
  c: Pick<Ctx, 'timing' | 'executor'>,
  activeSlots: readonly WorkerSlotEntry[],
  profileId: string | undefined,
): 'global_limit' | 'profile_limit' | null {
  const globalCap = c.timing.maxConcurrentWorkers ?? 0
  if (globalCap > 0 && activeSlots.length >= globalCap) return 'global_limit'
  if (profileId && isProfileSaturated(c, activeSlots, profileId)) return 'profile_limit'
  return null
}

function allocateSlotWaitSeq(c: Pick<Ctx, 'db'>): number {
  const prev = Number(getState(c.db, WORKER_SLOT_SEQ_KEY) ?? '0') || 0
  const next = prev + 1
  setState(c.db, WORKER_SLOT_SEQ_KEY, String(next))
  return next
}

function releaseWorkerSlotInTx(c: Ctx, assignmentId: string): void {
  const deletedWait = deleteState(c.db, `${WORKER_SLOT_WAIT_PREFIX}${assignmentId}`)
  const deletedSlot = deleteState(c.db, `${WORKER_SLOT_PREFIX}${assignmentId}`)
  if (!deletedSlot && !deletedWait) return
  const activeSlots = listActiveWorkerSlots(c, true)
  const waitRows = listStateByPrefix(c.db, WORKER_SLOT_WAIT_PREFIX)
  if (waitRows.length === 0) return
  const waiters: WorkerSlotWaitEntry[] = []
  const badKeys: string[] = []
  for (const row of waitRows) {
    try {
      const parsed = JSON.parse(row.value) as WorkerSlotWaitEntry
      if (parsed?.assignmentId && parsed?.ticketId) waiters.push(parsed)
      else badKeys.push(row.key)
    } catch {
      badKeys.push(row.key)
    }
  }
  if (badKeys.length > 0) deleteStates(c.db, badKeys)
  waiters.sort(
    (a, b) =>
      a.enqueuedAt - b.enqueuedAt || a.seq - b.seq || a.assignmentId.localeCompare(b.assignmentId),
  )
  for (const w of waiters) {
    const aRow = getAssignmentStatusAndRole(c.db, w.assignmentId)
    if (!aRow || aRow.status !== 'pending' || !liveTicket(c, w.ticketId)) {
      deleteState(c.db, `${WORKER_SLOT_WAIT_PREFIX}${w.assignmentId}`)
      continue
    }
    if (slotBlockReason(c, activeSlots, w.profileId) !== null) continue
    deleteState(c.db, `${WORKER_SLOT_WAIT_PREFIX}${w.assignmentId}`)
    const reserved: WorkerSlotEntry = {
      assignmentId: w.assignmentId,
      ticketId: w.ticketId,
      ...(w.profileId ? { profileId: w.profileId } : {}),
      acquiredAt: c.now(),
    }
    setStateJson(c.db, `${WORKER_SLOT_PREFIX}${w.assignmentId}`, reserved)
    activeSlots.push(reserved)
    enqueueEffect(c, 'launch', { assignmentId: w.assignmentId }, c.now())
  }
}

// Claude Code runs one turn per process, so pending Inputs are delivered as a new
// Assignment that resumes the Ticket's last session.
export function startFollowUp(c: Ctx, ticketId: string): boolean {
  const pending = listPendingTicketInputs(c.db, ticketId)
  if (pending.length === 0) return false
  deleteState(c.db, `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`)
  // The run continues the deepest chain among what it answers: a person's message is depth 0, an
  // agent's request or a reminder carries its own; findings from a review keep the ticket's depth.
  const depth = Math.max(
    ...pending.map((i) =>
      i.triggerId ? (loadTrigger(c, i.triggerId).origin?.depth ?? 0) : latestDepth(c, ticketId),
    ),
  )
  const items: ContextItem[] = pending.flatMap((i) => [
    i.item,
    ...(i.triggerId ? fileContextItems(loadTrigger(c, i.triggerId)) : []),
  ])
  const prompt = `${pending.length} new message(s) arrived on threads this ticket follows (${items.map((i) => i.url).join(', ')}).`
  const assignmentId = createAssignment(c, ticketId, prompt, items, {
    resumeRef: writerSession(c, ticketId),
    cause: 'followup',
    depth,
  })
  bindInputsToAssignment(
    c.db,
    pending.map((i) => i.id),
    assignmentId,
  )
  return true
}

export function deliverFollowUp(c: Ctx, ticketId: string): boolean {
  const pending = listPendingTicketInputs(c.db, ticketId)
  if (pending.length === 0) return false
  deleteState(c.db, `ticket_stopped:${ticketId}`)
  deleteState(c.db, `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`)
  clearTicketStalled(c, ticketId)
  const p = ticketPlacement(c, ticketId)
  if (c.roles.length > 0 && p?.role) {
    if (p.roleUnplaced) return false
    if (!hasPendingRoleFollowupEffect(c.db, ticketId)) {
      c.hooks?.enqueueRoleCard?.(c, {
        kind: 'followup',
        ticketId,
        role: p.role,
        inputIds: pending.map((i) => i.id),
      })
    }
    clearDeferredStart(c.db, ticketId)
    return true
  }
  const started = startFollowUp(c, ticketId)
  if (started) clearDeferredStart(c.db, ticketId)
  return started
}

function resolveCapabilityClass(
  c: Pick<Ctx, 'db' | 'settings'>,
  opts: { assignmentId?: string; role?: string; placement?: { capability?: unknown } | null },
): string {
  const capVal = opts.assignmentId
    ? getStateJson<string>(c.db, `assignment_cap:${opts.assignmentId}`)
    : undefined
  const placementCapability =
    typeof opts.placement?.capability === 'string' && opts.placement.capability
      ? opts.placement.capability
      : undefined
  // `c.settings.defaultClass` is the default capability class (e.g. 'coder.high'), not a dataClass.
  return (
    capVal ??
    (opts.role === 'review' && c.settings.review
      ? c.settings.review.capability
      : (placementCapability ?? c.settings.defaultClass))
  )
}

export async function runLaunch(c: Ctx, payload: { assignmentId: string }) {
  const a = getAssignmentForLaunch(c.db, payload.assignmentId)
  if (!a || a.status !== 'pending') return
  const p = ticketPlacement(c, a.ticketId)
  const capability = resolveCapabilityClass(c, {
    assignmentId: a.id,
    role: a.role,
    placement: p,
  })
  // §8.4: with several Profiles, pick one that may do this class of work on this data. A resumed
  // session stays on the Profile that started it; otherwise the Ticket goes back to the Profile
  // it last ran on in the same role.
  const roleCfg =
    c.roles.length > 0
      ? c.roles.find(
          (r) =>
            r.name === (a.role === 'review' ? (c.settings.review?.role ?? 'reviewer') : p?.role),
        )
      : undefined
  let profileId: string | undefined
  const activeSlots = tx(c.db, () => listActiveWorkerSlots(c, true)).filter(
    (s) => s.assignmentId !== a.id,
  )
  const profileOverride = getStateJson<{ profile?: string }>(
    c.db,
    `${PROFILE_OVERRIDE_PREFIX}${a.ticketId}`,
  )?.profile
  const branchSeed =
    a.role === 'work' && !a.sessionRef
      ? getStateJson<TicketBranchSeed>(c.db, `${BRANCH_SEED_KEY_PREFIX}${a.ticketId}`)
      : undefined
  if (c.executor.profiles?.length) {
    // When a user explicitly overrides the profile on manual retry, intentionally allow
    // selecting any configured profile (bypassing roleCfg.workers) as long as placement rules pass.
    const candidateProfiles = profileOverride
      ? c.executor.profiles
      : roleCfg
        ? c.executor.profiles.filter((prof) => roleCfg.workers.includes(prof.id))
        : c.executor.profiles
    const req = {
      capability,
      dataClass: p?.dataClass ?? c.settings.placement.dataClasses.levels[0],
      affinity:
        profileOverride ??
        getLastLaunchedProfile(c.db, { ticketId: a.ticketId, role: a.role }) ??
        branchSeed?.forkFromProfile,
      pinned:
        profileOverride ??
        (a.sessionRef
          ? getLastLaunchedProfile(c.db, { sessionRef: a.sessionRef, role: a.role })
          : undefined),
    }
    let placed = !req.pinned
      ? place(
          req,
          candidateProfiles.filter((prof) => !isProfileSaturated(c, activeSlots, prof.id)),
          c.settings.placement,
        )
      : place(req, candidateProfiles, c.settings.placement)
    if (!placed.ok && !req.pinned) {
      // Distinguish true unplaced from temporary profile_limit saturation across all eligible profiles.
      placed = place(req, candidateProfiles, c.settings.placement)
    }
    if (!placed.ok) {
      // Profiles do not change while the Hub runs, so an Assignment nobody can take ends now;
      // the asker is told why, and a reply after changing workers.yaml and restarting tries again.
      tx(c.db, () => {
        releaseWorkerSlotInTx(c, a.id)
        journal(
          c,
          'placement.waiting',
          { ticketId: a.ticketId, assignmentId: a.id },
          { rejected: placed.rejected },
        )
        enqueueEffect(c, 'unplaced', { ticketId: a.ticketId, assignmentId: a.id })
      })
      return
    }
    profileId = placed.profileId
  }
  const blockReason = slotBlockReason(c, activeSlots, profileId)
  if (blockReason !== null) {
    tx(c.db, () => {
      deleteState(c.db, `${WORKER_SLOT_PREFIX}${a.id}`)
      const waitKey = `${WORKER_SLOT_WAIT_PREFIX}${a.id}`
      const existing = getStateJson<WorkerSlotWaitEntry>(c.db, waitKey)
      setStateJson(c.db, waitKey, {
        assignmentId: a.id,
        ticketId: a.ticketId,
        ...(profileId ? { profileId } : {}),
        enqueuedAt: existing?.enqueuedAt ?? c.now(),
        seq: existing?.seq ?? allocateSlotWaitSeq(c),
      } satisfies WorkerSlotWaitEntry)
      journal(
        c,
        'assignment.slot_queued',
        { ticketId: a.ticketId, assignmentId: a.id },
        {
          ...(profileId ? { profile: profileId } : {}),
          active: activeSlots.length,
          reason: blockReason,
        },
      )
      notePhase(c, a.ticketId)
    })
    return
  }
  const project =
    p && (p.projectId || p.project)
      ? findProjectByRef(c.projects, { id: p.projectId, name: p.project })
      : undefined
  const baseWorkspace = p?.workspace ?? (project ? projectWorkspaceOf(project) : undefined)
  const workspace = baseWorkspace
    ? (() => {
        const { env: _staleEnv, ...cleanWorkspace } = baseWorkspace
        return project?.env && Object.keys(project.env).length > 0
          ? { ...cleanWorkspace, env: { ...project.env } }
          : cleanWorkspace
      })()
    : undefined
  const isReadOnly = isReadOnlyTicket({
    assignmentRole: a.role,
    capability,
    placement: p ?? undefined,
    review: c.settings.review,
  })
  const dataClass = p?.dataClass ?? c.settings.placement.dataClasses.levels[0]
  const redactVerbose = isSecretDataClass(dataClass)
  const workerMemories = buildWorkerMemoryContext(
    c.db,
    {
      project: project?.name ?? p?.scope ?? undefined,
      role: roleCfg?.name ?? p?.role ?? undefined,
      ...(typeof p?.planId === 'number' ? { planId: p.planId } : {}),
      ...(profileId ? { worker: profileId } : {}),
    },
    c.now(),
  )
  const context = [
    ...workerMemories,
    ...(branchSeed?.historyContext ?? []),
    ...a.context.filter((i) => i.source !== 'memory_confirmed' && i.source !== 'memory_note'),
  ]
  const chosenProfileInfo = profileId
    ? c.executor.profiles?.find((prof) => prof.id === profileId)
    : undefined
  const shouldForkSession = Boolean(
    branchSeed?.forkFromSessionRef &&
    !a.sessionRef &&
    (!chosenProfileInfo || chosenProfileInfo.agent === 'claude_code'),
  )
  const effectiveResumeRef = shouldForkSession
    ? branchSeed!.forkFromSessionRef
    : (a.sessionRef ?? undefined)
  const debugMcp = resolveTicketDebugMcp(c, a.ticketId, roleCfg?.debugTools === true)
  const externalMcps = resolveTicketExternalMcps(c, a.ticketId, roleCfg?.mcpServers)
  let effectivePermissionMode: ClaudePermissionMode | undefined = isReadOnly
    ? undefined
    : p?.permissionMode
  let effectiveSandboxPolicy: CodexSandboxPolicy | undefined = isReadOnly
    ? undefined
    : p?.sandboxPolicy
  const effectiveEffort: ThinkingLevel | undefined = p?.effort
  if (chosenProfileInfo) {
    if (effectivePermissionMode && chosenProfileInfo.agent === 'claude_code') {
      const ceiling = effectiveClaudePermissionCeiling(chosenProfileInfo)
      if (!isPermissionModeWithinCeiling(effectivePermissionMode, ceiling)) {
        effectivePermissionMode = ceiling
      }
    }
    if (effectiveSandboxPolicy && chosenProfileInfo.agent === 'codex') {
      const ceiling = effectiveCodexSandboxCeiling(chosenProfileInfo)
      if (!isSandboxPolicyWithinCeiling(effectiveSandboxPolicy, ceiling)) {
        effectiveSandboxPolicy = ceiling
      }
    }
  }
  const specReadOnly =
    isReadOnly ||
    isReadOnlyOverride({
      permissionMode: effectivePermissionMode,
      sandboxPolicy: effectiveSandboxPolicy,
    })
  tx(c.db, () => {
    deleteState(c.db, `${WORKER_SLOT_WAIT_PREFIX}${a.id}`)
    if (profileOverride) {
      deleteState(c.db, `${PROFILE_OVERRIDE_PREFIX}${a.ticketId}`)
    }
    // Persist clamped/sanitized overrides back to TicketPlacement on work assignments so
    // TicketView and subsequent turns reflect the actual enforced values.
    if (
      a.role !== 'review' &&
      p &&
      (effectivePermissionMode !== p.permissionMode || effectiveSandboxPolicy !== p.sandboxPolicy)
    ) {
      const nextPlacement = { ...p }
      if (effectivePermissionMode) nextPlacement.permissionMode = effectivePermissionMode
      else delete nextPlacement.permissionMode
      if (effectiveSandboxPolicy) nextPlacement.sandboxPolicy = effectiveSandboxPolicy
      else delete nextPlacement.sandboxPolicy
      updateTicketPlacement(c.db, a.ticketId, nextPlacement)
    }
    setStateJson(c.db, `${WORKER_SLOT_PREFIX}${a.id}`, {
      assignmentId: a.id,
      ticketId: a.ticketId,
      ...(profileId ? { profileId } : {}),
      acquiredAt: c.now(),
    } satisfies WorkerSlotEntry)
    journal(
      c,
      'assignment.launched',
      { ticketId: a.ticketId, assignmentId: a.id },
      {
        ...(profileId ? { profile: profileId } : {}),
        ...(debugMcp ? { debugMcp: true } : {}),
        ...(effectivePermissionMode ? { permissionMode: effectivePermissionMode } : {}),
        ...(effectiveSandboxPolicy ? { sandboxPolicy: effectiveSandboxPolicy } : {}),
        ...(effectiveEffort ? { effort: effectiveEffort } : {}),
      },
    )
  })
  const priorSessionCostUsd = effectiveResumeRef
    ? getLatestCumulativeSessionCostUsd(c.db, effectiveResumeRef)
    : undefined
  c.executor.launch({
    assignmentId: a.id,
    ticketId: a.ticketId,
    shortName: a.shortName,
    prompt: a.prompt,
    context,
    resumeRef: effectiveResumeRef,
    ...(shouldForkSession ? { forkSession: true } : {}),
    ...(priorSessionCostUsd !== undefined ? { priorSessionCostUsd } : {}),
    ...(profileId ? { profileId } : {}),
    capability,
    ...(roleCfg?.skills?.length ? { localSkillNames: roleCfg.skills } : {}),
    ...(a.role !== 'work' ? { role: a.role } : {}),
    ...(specReadOnly ? { readOnly: true } : {}),
    ...(effectivePermissionMode ? { permissionMode: effectivePermissionMode } : {}),
    ...(effectiveSandboxPolicy ? { sandboxPolicy: effectiveSandboxPolicy } : {}),
    ...(effectiveEffort ? { effort: effectiveEffort } : {}),
    ...(redactVerbose ? { redactVerbose: true } : {}),
    ...(workspace ? { workspace } : {}),
    ...(debugMcp ? { debugMcp } : {}),
    ...(externalMcps.length ? { externalMcps } : {}),
  })
}

function resolveTicketExternalMcps(
  c: Ctx,
  ticketId: string,
  roleMcpIds: readonly string[] | undefined,
) {
  if (!roleMcpIds?.length || !c.integrations) return []
  const mandate = getTicketMandateRaw<{ triggerId?: string }>(c.db, ticketId)
  const triggerId = mandate?.triggerId
  if (!triggerId) return []
  try {
    const trig = loadTrigger(c, triggerId)
    if (
      trig.actor?.human !== true ||
      trig.addressed !== 'direct' ||
      !DIRECT_DEBUG_MCP_SOURCES.has(trig.source) ||
      Boolean(trig.origin)
    ) {
      return []
    }
  } catch {
    return []
  }
  return c.integrations.resolveWorkerMcps(roleMcpIds)
}

const DIRECT_DEBUG_MCP_SOURCES = new Set(['gui', 'cli'])

const PROFILE_OVERRIDE_PREFIX = 'ticket_profile_override:'
const QUOTA_WAIT_NOTIFIED_PREFIX = 'quota_wait_notified:'

export interface RetryTicketOptions {
  fresh?: boolean
  profile?: string
}

export type RetryTicketResult =
  | 'retried'
  | 'not_found'
  | 'forbidden'
  | 'ended'
  | 'busy'
  | 'unknown_profile'
  | 'incompatible_profile'

function resolveTicketDebugMcp(
  c: Ctx,
  ticketId: string,
  roleEnabled: boolean,
): DebugMcpConfig | undefined {
  if (!roleEnabled || !c.resolveDebugMcp) return undefined
  const mandate = getTicketMandateRaw<{ triggerId?: string }>(c.db, ticketId)
  const triggerId = mandate?.triggerId
  if (!triggerId) return undefined
  try {
    const trig = loadTrigger(c, triggerId)
    if (
      trig.actor?.human !== true ||
      trig.addressed !== 'direct' ||
      !DIRECT_DEBUG_MCP_SOURCES.has(trig.source) ||
      Boolean(trig.origin)
    ) {
      return undefined
    }
  } catch {
    return undefined
  }
  return c.resolveDebugMcp()
}

export function executorEvents(c: Ctx, onStateChanged?: () => void): ExecutorEvents {
  return {
    started(assignmentId, sessionRef, assignee, meta) {
      let pruned: CheckpointRow[] = []
      tx(c.db, () => {
        markAssignmentRunning(c.db, assignmentId, sessionRef)
        const ticketId = assignmentTicket(c, assignmentId)
        if (meta?.checkpoint) {
          insertCheckpoint(c.db, {
            id: meta.checkpoint.id,
            ticketId,
            assignmentId,
            ref: meta.checkpoint.ref,
            commitSha: meta.checkpoint.commitSha,
            treeSha: meta.checkpoint.treeSha,
            workspaceDir: meta.checkpoint.workspaceDir,
            kind: meta.checkpoint.kind,
            createdAt: meta.checkpoint.createdAt,
          })
          pruned = pruneExcessCheckpoints(c.db, ticketId, MAX_CHECKPOINTS_PER_TICKET)
        }
        journal(
          c,
          'assignment.started',
          { ticketId, assignmentId },
          {
            session: sessionRef,
            ...(assignee ? { assignee } : {}),
            ...(meta?.archive ? { archive: meta.archive } : {}),
            ...(meta?.checkpoint
              ? { checkpointId: meta.checkpoint.id, checkpointRef: meta.checkpoint.ref }
              : {}),
          },
        )
        notePhase(c, ticketId)
      })
      if (pruned.length > 0) {
        void schedulePrunedRefCleanup(c, pruned)
      }
    },
    accepted(assignmentId) {
      tx(c.db, () => {
        markAssignmentAccepted(c.db, assignmentId)
        const a = getAssignmentStatusAndRole(c.db, assignmentId)
        const ticketId = a?.ticketId ?? assignmentTicket(c, assignmentId)
        if (!a || a.role === 'work') {
          deleteState(c.db, `${BRANCH_SEED_KEY_PREFIX}${ticketId}`)
        }
        journal(c, 'assignment.accepted', {
          ticketId,
          assignmentId,
        })
      })
    },
    report(assignmentId, report) {
      tx(c.db, () => {
        const ticketId = assignmentTicket(c, assignmentId)
        applyReport(c, assignmentId, report)
        if (report.status !== 'progress') {
          releaseWorkerSlotInTx(c, assignmentId)
        }
        if (
          report.status === 'ready' ||
          report.status === 'progress' ||
          report.status === 'waiting' ||
          report.status === 'dropped'
        ) {
          clearTicketStalled(c, ticketId)
          if (report.status !== 'progress') {
            deleteState(c.db, `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`)
          }
        }
        notePhase(c, ticketId)
      })
      onStateChanged?.()
    },
    activity(assignmentId, item) {
      tx(c.db, () => {
        const a = getAssignmentStatusAndRole(c.db, assignmentId)
        // Late noise after a run ended is dropped, not recorded.
        if (!a || a.status === 'ended') return
        clearTicketStalled(c, a.ticketId)
        const rows = recordAssignmentActivity(c.db, {
          ticketId: a.ticketId,
          assignmentId,
          kind: item.kind,
          text: item.text,
          ...(item.meta ? { meta: item.meta } : {}),
          at: c.now(),
        })
        for (const row of rows) {
          c.notifyChange?.({ kind: 'ticket.activity', ticketId: a.ticketId, activity: row })
        }
        if (item.meta?.todos?.length) {
          const reconciled = reconcileAgentTodos(c.db, a.ticketId, item.meta.todos, c.now())
          if (reconciled.changed) {
            journal(
              c,
              'ticket.todo.reconciled',
              { ticketId: a.ticketId, assignmentId },
              { count: reconciled.items.length, source: 'agent' },
            )
            c.notifyChange?.({ kind: 'ticket.todos', ticketId: a.ticketId })
          }
        }
      })
    },
    ended(assignmentId, outcome) {
      tx(c.db, () => {
        const failed = outcome.reason === 'error'
        const endedAt = c.now()
        const settledRows = settleRunningActivities(
          c.db,
          assignmentId,
          failed ? 'error' : 'ok',
          endedAt,
        )
        markAssignmentEnded(
          c.db,
          assignmentId,
          failed ? `error: ${outcome.message}` : outcome.reason,
          failed ? outcome.kind : null,
          true,
        )
        const ticketId = assignmentTicket(c, assignmentId)
        if (outcome.run?.checkpointId && typeof outcome.run.filesChanged === 'boolean') {
          updateCheckpointFilesChanged(
            c.db,
            outcome.run.checkpointId,
            outcome.run.filesChanged,
            outcome.run.changedFileCount,
          )
        }
        releaseWorkerSlotInTx(c, assignmentId)
        for (const row of settledRows) {
          c.notifyChange?.({ kind: 'ticket.activity', ticketId, activity: row })
        }
        journal(
          c,
          'assignment.ended',
          { ticketId, assignmentId },
          {
            ...(failed
              ? { outcome: 'error', failure: outcome.kind, message: outcome.message }
              : { outcome: outcome.reason }),
            ...runFields(outcome.run),
          },
        )
        if (failed) {
          recordTicketErrorForStall(c, ticketId, outcome.message)
          if (outcome.kind !== 'quota') {
            deleteState(c.db, `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`)
          }
        } else {
          clearTicketStalled(c, ticketId)
          deleteState(c.db, `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`)
        }
        // New human input takes priority and carries on in the same session.
        if (c.roles.length > 0) {
          const row = getAssignmentStatusAndRole(c.db, assignmentId)
          if (row?.role === 'review') {
            const cycle = getReviewCycleState(c.db, ticketId)
            if (cycle?.reviewAssignmentId === assignmentId && cycle.status === 'verdict_given')
              c.hooks?.finishReviewVerdict?.(c, ticketId, cycle)
          }
          if (
            liveTicket(c, ticketId) &&
            !activeAssignment(c, ticketId) &&
            !deliverFollowUp(c, ticketId) &&
            failed
          ) {
            scheduleRetry(c, ticketId, assignmentId, outcome)
          }
        } else if (
          liveTicket(c, ticketId) &&
          !startFollowUp(c, ticketId) &&
          !startWrapUp(c, ticketId, assignmentId) &&
          failed
        ) {
          scheduleRetry(c, ticketId, assignmentId, outcome)
        }
        notePhase(c, ticketId)
      })
      onStateChanged?.()
    },
  }
}

function runFields(run: RunSummary | undefined): Record<string, unknown> {
  if (!run) return {}
  return {
    archive: run.archive,
    durationMs: run.endedAt - run.startedAt,
    ...(run.firstEventAt !== undefined ? { firstEventMs: run.firstEventAt - run.startedAt } : {}),
    exitCodes: run.exitCodes,
    repairs: run.repairs,
    ...(run.checkpointId ? { checkpointId: run.checkpointId } : {}),
    ...(run.filesChanged !== undefined ? { filesChanged: run.filesChanged } : {}),
    ...(run.usage ? { usage: run.usage } : {}),
  }
}

// §12 for agent runs: back off (default 5min → 1h) in the same session; tell a human on the 3rd
// consecutive failure and stop after the 10th. Quota waits for its reset and does not count.
function scheduleRetry(
  c: Ctx,
  ticketId: string,
  assignmentId: string,
  outcome: Extract<Outcome, { reason: 'error' }>,
) {
  if (outcome.kind === 'quota') {
    const rawAt = outcome.retryAt
    const fallbackAt = c.now() + c.timing.quotaWaitMs
    const at =
      typeof rawAt === 'number' &&
      Number.isFinite(rawAt) &&
      !Number.isNaN(new Date(rawAt).getTime())
        ? rawAt
        : fallbackAt
    const retryAtIso = new Date(at).toISOString()
    const notice = `${ticketId} hit a usage quota limit and is paused until ${retryAtIso}. You can retry sooner with \`superagent ticket retry ${ticketId} --fresh\` or switch executor with \`--profile <id>\`.`
    const channel = ticketChannel(c, ticketId)
    const suppressIntermediateReply = Boolean(channel.integrationId)
    const p = ticketPlacement(c, ticketId)
    const prevNotice = getStateJson<{ retryAt?: number; notifiedAt?: number }>(
      c.db,
      `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`,
    )
    const alreadyNotified = Boolean(prevNotice)
    enqueueEffect(c, 'retry', { ticketId, after: assignmentId }, at)
    if (!alreadyNotified) {
      setStateJson(c.db, `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`, {
        retryAt: at,
        notifiedAt: c.now(),
      })
      if (!suppressIntermediateReply) {
        enqueueReply(c, ticketId, channel, notice, { skipConversation: !!p?.role })
      }
      if (p?.role) {
        const isPlanScoped = typeof p.planId === 'number' && p.mode !== 'plan'
        if (isPlanScoped) {
          appendConversation(
            c.db,
            c.now,
            {
              speaker: 'router',
              author: 'router',
              ticketId,
              planId: p.planId!,
              to: planConversationScope(p.planId!),
              origin: 'system',
              originMeta: { sourceKind: 'system', ticketId, planId: p.planId! },
              status: 'waiting',
              text: notice,
            },
            c.notifyChange,
          )
        }
        const taskCard = buildTaskCard(c.db, ticketId, {
          event: 'waiting',
          role: p.role,
          rawText: notice,
          needsPerson: false,
          projects: c.projects,
        })
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'router',
            author: 'router',
            ticketId,
            ...(isPlanScoped ? { planId: p.planId!, to: 'main' } : {}),
            origin: 'forwarded',
            originMeta: {
              sourceKind: 'system',
              ticketId,
              ...(p.role ? { role: p.role } : {}),
              ...(isPlanScoped ? { planId: p.planId! } : {}),
            },
            status: 'waiting',
            taskCard,
            text: taskCard.summary,
          },
          c.notifyChange,
        )
      } else if (suppressIntermediateReply) {
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'router',
            author: 'router',
            ticketId,
            origin: 'system',
            originMeta: { sourceKind: 'system', ticketId },
            status: 'waiting',
            text: notice,
          },
          c.notifyChange,
        )
      }
    }
    journal(
      c,
      'retry.scheduled',
      { ticketId, assignmentId },
      {
        failure: 'quota',
        at,
        counted: false,
        notified: !alreadyNotified,
        ...(alreadyNotified ? { deduplicated: true } : {}),
        ...(!alreadyNotified && suppressIntermediateReply
          ? { retriedOnFailureSuppressed: true }
          : {}),
      },
    )
    return
  }
  const { attempt, role: assignmentRole } = getAssignmentStatusAndRole(c.db, assignmentId)!
  const channel = ticketChannel(c, ticketId)
  if (outcome.kind === 'environment' || attempt >= MAX_AGENT_ATTEMPTS) {
    const summary =
      outcome.kind === 'environment'
        ? outcome.message
        : `Giving up after ${attempt} failed attempts. Last error: ${outcome.message}`
    const reportId = insertReport(c.db, {
      ticketId,
      assignmentId,
      status: 'failed',
      data: { status: 'failed', summary },
      at: c.now(),
      origin: 'system',
    })
    const p = ticketPlacement(c, ticketId)
    if (c.roles.length > 0 && p?.role) {
      c.hooks?.handleRoleWorkerReport?.(c, ticketId, assignmentId, assignmentRole, reportId, {
        status: 'failed',
        summary,
      })
    } else {
      enqueueReply(
        c,
        ticketId,
        channel,
        `${ticketId} failed. ${summary}\n\nReply here to try again.`,
      )
    }
    journal(
      c,
      'retry.gave_up',
      { ticketId, assignmentId },
      {
        attempt,
        ...(outcome.kind === 'environment' ? { failure: 'environment' } : {}),
      },
    )
    return
  }
  const suppressIntermediateReply = Boolean(channel.integrationId)
  if (attempt === NOTIFY_AFTER_ATTEMPTS) {
    const notice = `${ticketId} has failed ${attempt} times in a row; still retrying. Last error: ${outcome.message}`
    const p = ticketPlacement(c, ticketId)
    if (!suppressIntermediateReply) {
      enqueueReply(c, ticketId, channel, notice, { skipConversation: !!p?.role })
    }
    if (p?.role) {
      const isPlanScoped = typeof p.planId === 'number' && p.mode !== 'plan'
      if (isPlanScoped) {
        appendConversation(
          c.db,
          c.now,
          {
            speaker: 'router',
            author: 'router',
            ticketId,
            planId: p.planId!,
            to: planConversationScope(p.planId!),
            origin: 'system',
            originMeta: { sourceKind: 'system', ticketId, planId: p.planId! },
            status: 'failed',
            text: notice,
          },
          c.notifyChange,
        )
      }
      const taskCard = buildTaskCard(c.db, ticketId, {
        event: 'failed',
        role: p.role,
        rawText: notice,
        needsPerson: true,
        projects: c.projects,
      })
      appendConversation(
        c.db,
        c.now,
        {
          speaker: 'router',
          author: 'router',
          ticketId,
          ...(isPlanScoped ? { planId: p.planId!, to: 'main' } : {}),
          origin: 'forwarded',
          originMeta: {
            sourceKind: 'system',
            ticketId,
            ...(p.role ? { role: p.role } : {}),
            ...(isPlanScoped ? { planId: p.planId! } : {}),
          },
          status: 'failed',
          taskCard,
          text: taskCard.summary,
        },
        c.notifyChange,
      )
    }
  }
  const at = c.now() + Math.min(c.timing.retryMaxMs, c.timing.retryBaseMs * 2 ** (attempt - 1))
  enqueueEffect(c, 'retry', { ticketId, after: assignmentId }, at)
  journal(
    c,
    'retry.scheduled',
    { ticketId, assignmentId },
    {
      failure: 'transient',
      attempt,
      at,
      notified: attempt === NOTIFY_AFTER_ATTEMPTS && !suppressIntermediateReply,
      ...(attempt === NOTIFY_AFTER_ATTEMPTS && suppressIntermediateReply
        ? { retriedOnFailureSuppressed: true }
        : {}),
    },
  )
}

export async function runRetry(c: Ctx, payload: { ticketId: string; after: string }) {
  tx(c.db, () => {
    if (!liveTicket(c, payload.ticketId) || activeAssignment(c, payload.ticketId)) return
    const last = getLatestAssignmentForRetry(c.db, payload.ticketId)!
    // Something else (e.g. a follow-up) has run since; this retry is stale.
    if (last.id !== payload.after) {
      journal(c, 'retry.stale', { ticketId: payload.ticketId, assignmentId: payload.after })
      return
    }
    const attempt = last.failure === 'quota' ? last.attempt : last.attempt + 1
    if (last.accepted && last.sessionRef) {
      createAssignment(
        c,
        payload.ticketId,
        `Your previous run on this ticket stopped with an error (${last.endedReason}). Check the workspace and continue.`,
        last.context,
        { resumeRef: last.sessionRef, attempt, cause: 'retry', role: last.role },
      )
    } else {
      createAssignment(c, payload.ticketId, last.prompt, last.context, {
        attempt,
        cause: 'retry',
        role: last.role,
      })
    }
    notePhase(c, payload.ticketId)
  })
}

function cancelTicketEffects(c: Ctx, ticketId: string) {
  cancelPendingEffectsForTicket(c.db, ticketId, [
    'role_card',
    'retry',
    'review_deadline',
    'relay_deadline',
  ])
  deleteStates(c.db, [`review_cycle:${ticketId}`, `role_session_active:${ticketId}`])
}

function cancelOpenAssignments(c: Ctx, ticketId: string, outcome: 'stopped' | 'closed') {
  for (const assignmentId of listOpenAssignmentIds(c.db, ticketId)) {
    markAssignmentEnded(c.db, assignmentId, outcome, null)
    releaseWorkerSlotInTx(c, assignmentId)
    journal(c, 'assignment.ended', { ticketId, assignmentId }, { outcome })
    enqueueEffect(c, 'cancel', { assignmentId })
  }
  clearTicketStalled(c, ticketId)
}

// Stop an in-flight Ticket without ending it: cancels active worker runs, queued effects,
// and role sessions, leaving the Ticket in `person/answer` so the user can steer or close.
export function stopTicket(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
  reason?: string,
): 'stopped' | 'not_found' | 'forbidden' | 'ended' {
  const res = tx(c.db, (): 'stopped' | 'not_found' | 'forbidden' | 'ended' => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return 'not_found'
    if (!by.admin && ticketPlacement(c, ticketId)?.initiator !== by.login) return 'forbidden'
    if (row.ended || row.archived) return 'ended'
    cancelOpenAssignments(c, ticketId, 'stopped')
    cancelTicketEffects(c, ticketId)
    deleteStates(c.db, [
      `${PROFILE_OVERRIDE_PREFIX}${ticketId}`,
      `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`,
    ])
    setStateJson(c.db, `ticket_stopped:${ticketId}`, {
      by: by.login,
      at: c.now(),
      ...(reason ? { reason } : {}),
    })
    journal(c, 'ticket.stopped', { ticketId }, { by: by.login, ...(reason ? { reason } : {}) })
    notePhase(c, ticketId)
    return 'stopped'
  })
  if (res === 'stopped') {
    if (c.cancelRoleSession) {
      c.cancelRoleSession(ticketId)
    } else {
      void Promise.resolve(c.roleSessions?.cancel?.(ticketId)).catch(() => {})
    }
  }
  return res
}

export function updatePendingInput(
  c: Ctx,
  ticketId: string,
  inputId: number,
  text: string,
  by: { login: string; admin: boolean },
): 'updated' | 'not_found' | 'forbidden' | 'ended' | 'input_not_found' | 'already_bound' {
  return tx(c.db, () => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return 'not_found'
    const initiator = ticketPlacement(c, ticketId)?.initiator
    if (!by.admin && (!initiator || initiator !== by.login)) return 'forbidden'
    if (row.ended || row.archived) return 'ended'
    const res = updatePendingTicketInput(c.db, ticketId, inputId, text)
    if (res === 'not_found') return 'input_not_found'
    if (res === 'already_bound') return 'already_bound'
    journal(c, 'ticket.input.updated', { ticketId }, { by: by.login, inputId })
    c.notifyChange?.({ kind: 'ticket.inputs', ticketId })
    return 'updated'
  })
}

export function cancelPendingInput(
  c: Ctx,
  ticketId: string,
  inputId: number,
  by: { login: string; admin: boolean },
): 'deleted' | 'not_found' | 'forbidden' | 'ended' | 'input_not_found' | 'already_bound' {
  return tx(c.db, () => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return 'not_found'
    const initiator = ticketPlacement(c, ticketId)?.initiator
    if (!by.admin && (!initiator || initiator !== by.login)) return 'forbidden'
    if (row.ended || row.archived) return 'ended'
    const res = deletePendingTicketInput(c.db, ticketId, inputId)
    if (res === 'not_found') return 'input_not_found'
    if (res === 'already_bound') return 'already_bound'
    journal(c, 'ticket.input.canceled', { ticketId }, { by: by.login, inputId })
    c.notifyChange?.({ kind: 'ticket.inputs', ticketId })
    return 'deleted'
  })
}

const MAX_REDIRECT_REASON_LEN = 64

function normalizeRedirectReason(reason?: string): string | undefined {
  if (!reason) return undefined
  const trimmed = reason.trim()
  if (!trimmed) return undefined
  const code = trimmed
    .toLowerCase()
    .replace(/[^a-z0-9._-]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .slice(0, MAX_REDIRECT_REASON_LEN)
  return code || 'user_redirect'
}

// Cancel the active turn without setting `ticket_stopped`, then immediately launch pending
// follow-up inputs on the same session via `deliverFollowUp`.
export function interruptAndRedirect(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
  reason?: string,
): 'redirected' | 'not_found' | 'forbidden' | 'ended' | 'no_pending_inputs' {
  const normalizedReason = normalizeRedirectReason(reason)
  const res = tx(
    c.db,
    (): 'redirected' | 'not_found' | 'forbidden' | 'ended' | 'no_pending_inputs' => {
      const row = getTicketLifecycle(c.db, ticketId)
      if (!row) return 'not_found'
      const initiator = ticketPlacement(c, ticketId)?.initiator
      if (!by.admin && (!initiator || initiator !== by.login)) return 'forbidden'
      if (row.ended || row.archived) return 'ended'
      const pending = listPendingTicketInputs(c.db, ticketId)
      if (pending.length === 0) return 'no_pending_inputs'
      cancelOpenAssignments(c, ticketId, 'stopped')
      cancelTicketEffects(c, ticketId)
      deleteStates(c.db, [`${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`])
      journal(
        c,
        'ticket.redirected',
        { ticketId },
        {
          by: by.login,
          pendingCount: pending.length,
          ...(normalizedReason ? { reason: normalizedReason } : {}),
        },
      )
      deliverFollowUp(c, ticketId)
      notePhase(c, ticketId)
      c.notifyChange?.({ kind: 'ticket.inputs', ticketId })
      return 'redirected'
    },
  )
  if (res === 'redirected') {
    if (c.cancelRoleSession) {
      c.cancelRoleSession(ticketId)
    } else {
      void Promise.resolve(c.roleSessions?.cancel?.(ticketId)).catch(() => {})
    }
  }
  return res
}

// Retry a failed, blocked, stopped, or unplaced Ticket: clears terminal failure/stop markers and
// re-enqueues execution (via a fresh followup RoleCard for role-owned tickets, or a new retry
// Assignment for direct worker tickets).
export function retryTicket(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
  opts?: RetryTicketOptions,
): RetryTicketResult {
  const requestedProfile = opts?.profile !== undefined ? opts.profile.trim() : undefined
  return tx(c.db, () => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return 'not_found'
    const placement = getTicketPlacementRaw<Record<string, any>>(c.db, ticketId) ?? undefined
    if (!by.admin && placement?.initiator !== by.login) return 'forbidden'
    if (row.ended || row.archived) return 'ended'
    if (hasActiveAssignment(c.db, ticketId) || hasPendingRoleCardEffect(c.db, ticketId))
      return 'busy'

    const isRoleOwned = typeof placement?.role === 'string' && placement.role && c.roles.length > 0
    const last = isRoleOwned ? undefined : getLatestAssignmentForRetry(c.db, ticketId)
    if (opts?.profile !== undefined) {
      const selectedProfile = requestedProfile
        ? (c.executor.profiles ?? []).find((prof) => prof.id === requestedProfile)
        : undefined
      if (!selectedProfile) return 'unknown_profile'
      const capability = resolveCapabilityClass(c, {
        role: !isRoleOwned ? last?.role : undefined,
        placement,
      })
      const dataClass =
        typeof placement?.dataClass === 'string' && placement.dataClass
          ? placement.dataClass
          : c.settings.placement.dataClasses.levels[0]
      const placed = place(
        { capability, dataClass, pinned: selectedProfile.id },
        [selectedProfile],
        c.settings.placement,
      )
      if (!placed.ok) return 'incompatible_profile'
    }

    deleteStates(c.db, [
      `ticket_stopped:${ticketId}`,
      `role_session_failed:${ticketId}`,
      `role_final_report:${ticketId}`,
      `role_session_active:${ticketId}`,
      `review_cycle:${ticketId}`,
      `lead_waiting_target:${ticketId}`,
      `lead_answer_count:${ticketId}`,
      `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`,
    ])
    cancelPendingEffectsForTicket(c.db, ticketId, ['retry'])
    if (requestedProfile) {
      setStateJson(c.db, `${PROFILE_OVERRIDE_PREFIX}${ticketId}`, {
        profile: requestedProfile,
        at: c.now(),
      })
    } else {
      deleteState(c.db, `${PROFILE_OVERRIDE_PREFIX}${ticketId}`)
    }
    if (placement && 'roleUnplaced' in placement) {
      const cleaned = { ...placement }
      delete cleaned.roleUnplaced
      updateTicketPlacement(c.db, ticketId, cleaned)
    }

    if (isRoleOwned) {
      const lastProfile = getLastLaunchedProfile(c.db, { ticketId, role: 'work' })
      const profileChanged = Boolean(requestedProfile && requestedProfile !== lastProfile)
      const forceFresh = Boolean(opts?.fresh) || profileChanged
      if (forceFresh) {
        setStateJson(c.db, `role_session_reset:${ticketId}:${placement.role}`, {
          reason: 'manual_retry',
          trigger: opts?.fresh ? 'fresh_retry' : 'profile_switch',
          at: c.now(),
        })
      }
      const notes = [
        'Retry requested by user.',
        ...(forceFresh ? ['Start a fresh session.'] : []),
        ...(requestedProfile ? [`Preferred executor profile: ${requestedProfile}.`] : []),
      ]
      const item: ContextItem = {
        source: 'superagent',
        author: by.login,
        url: `superagent://${ticketId}/retry`,
        title: 'Manual retry',
        text: notes.join(' '),
      }
      const inputId = insertTicketInput(c.db, ticketId, null, item)
      c.hooks?.enqueueRoleCard?.(c, {
        kind: 'followup',
        ticketId,
        role: placement.role,
        inputIds: [inputId],
      })
    } else {
      if (last) {
        const lastProfile = getLastLaunchedProfile(c.db, { ticketId, role: last.role })
        const profileChanged = Boolean(requestedProfile && requestedProfile !== lastProfile)
        const forceFresh = Boolean(opts?.fresh) || profileChanged
        const resume = !forceFresh && !!(last.accepted && last.sessionRef)
        const freshPrompt = getLatestTaskAssignmentPrompt(c.db, ticketId, last.role) ?? last.prompt
        createAssignment(
          c,
          ticketId,
          resume ? 'Retry requested by user. Check the workspace and continue.' : freshPrompt,
          last.context,
          {
            ...(resume ? { resumeRef: last.sessionRef! } : {}),
            attempt: last.attempt + 1,
            cause: 'retry',
            role: last.role,
          },
        )
      } else {
        const mandate = getTicketMandateRaw<{ triggerId?: string }>(c.db, ticketId)
        const orig = mandate?.triggerId ? loadTrigger(c, mandate.triggerId) : undefined
        const ctxItems: ContextItem[] = orig
          ? [
              {
                source: orig.source,
                author: orig.actor.login,
                url: String(orig.meta.url ?? orig.threadUrl),
                text: orig.text,
              },
            ]
          : []
        createAssignment(c, ticketId, orig?.guidance || `Continue ticket ${ticketId}.`, ctxItems, {
          attempt: 1,
          cause: 'retry',
          role: 'work',
        })
      }
    }

    journal(
      c,
      'ticket.retried',
      { ticketId },
      {
        by: by.login,
        ...(opts?.fresh ? { fresh: true } : {}),
        ...(requestedProfile ? { profile: requestedProfile } : {}),
      },
    )
    notePhase(c, ticketId)
    return 'retried'
  })
}

// A person ends the Ticket: whatever runs is stopped without a report, queued work is dropped
// (effects check that the Ticket is live), and the asker is told. The asker or an admin only.
export function closeTicket(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
  reason?: string,
): 'closed' | 'not_found' | 'forbidden' | 'ended' {
  const res = tx(c.db, (): 'closed' | 'not_found' | 'forbidden' | 'ended' => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return 'not_found'
    if (!by.admin && ticketPlacement(c, ticketId)?.initiator !== by.login) return 'forbidden'
    if (row.ended || row.archived) return 'ended'
    cancelOpenAssignments(c, ticketId, 'closed')
    cancelTicketEffects(c, ticketId)
    deleteStates(c.db, [
      `ticket_stopped:${ticketId}`,
      `${PROFILE_OVERRIDE_PREFIX}${ticketId}`,
      `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`,
    ])
    journal(c, 'ticket.closed', { ticketId }, { by: by.login })
    enqueueReply(
      c,
      ticketId,
      ticketChannel(c, ticketId),
      `${ticketId} was closed by ${by.login}${reason ? `: ${reason}` : '.'}`,
    )
    endTicket(c, ticketId, 'closed')
    return 'closed'
  })
  if (res === 'closed') {
    void Promise.resolve(c.roleSessions?.cancel?.(ticketId)).catch(() => {})
  }
  return res
}

// Archive a Ticket from `ended` or `person/*` (implicitly closing `person/*` first).
// In-progress tickets (`working`, `working/queued`, `idle`) must be closed before archiving.
export function archiveTicket(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
  reason?: string,
): 'archived' | 'not_found' | 'forbidden' | 'already_archived' | 'in_progress' {
  const res = tx(
    c.db,
    (): 'archived' | 'not_found' | 'forbidden' | 'already_archived' | 'in_progress' => {
      const row = getTicketLifecycle(c.db, ticketId)
      if (!row) return 'not_found'
      if (!by.admin && ticketPlacement(c, ticketId)?.initiator !== by.login) return 'forbidden'
      if (row.archived) return 'already_archived'
      const phase = phaseOf(c, ticketId, row.ended, row.archived)
      if (phase !== 'ended' && phase !== 'idle' && !phase.startsWith('person/'))
        return 'in_progress'
      if (!row.ended) {
        cancelOpenAssignments(c, ticketId, 'closed')
        cancelTicketEffects(c, ticketId)
        deleteState(c.db, `ticket_stopped:${ticketId}`)
        journal(c, 'ticket.closed', { ticketId }, { by: by.login })
        endTicket(c, ticketId, reason ?? 'archived')
      }
      archiveTicketRecord(c, ticketId, { by: by.login, at: c.now(), ...(reason ? { reason } : {}) })
      return 'archived'
    },
  )
  if (res === 'archived') {
    void Promise.resolve(c.roleSessions?.cancel?.(ticketId)).catch(() => {})
  }
  return res
}

// Unarchive an archived Ticket back into `ended`, preserving its original `ended.reason`.
export function unarchiveTicket(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
): 'unarchived' | 'not_found' | 'forbidden' | 'not_archived' {
  return tx(c.db, () => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return 'not_found'
    if (!by.admin && ticketPlacement(c, ticketId)?.initiator !== by.login) return 'forbidden'
    if (!row.archived) return 'not_archived'
    clearTicketArchived(c.db, ticketId)
    if (!row.ended) {
      endTicket(c, ticketId, 'closed')
    }
    journal(c, 'ticket.unarchived', { ticketId }, { by: by.login })
    notePhase(c, ticketId)
    return 'unarchived'
  })
}

// A person takes an ended or archived Ticket up again; the caller then delivers their instructions on
// `thread` as a follow-up, which resumes the writer's session. A Ticket that started elsewhere
// (e.g. GitHub) is subscribed to that thread here. The asker or an admin only.
export function reopenTicket(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean },
  thread: string,
): 'reopened' | 'not_found' | 'forbidden' | 'open' {
  return tx(c.db, () => {
    const row = getTicketLifecycle(c.db, ticketId)
    if (!row) return 'not_found'
    if (!by.admin && ticketPlacement(c, ticketId)?.initiator !== by.login) return 'forbidden'
    if (!row.ended && !row.archived) return 'open'
    reopenTicketRow(c.db, ticketId)
    deleteStates(c.db, [
      `ticket_stopped:${ticketId}`,
      `role_final_report:${ticketId}`,
      `role_session_failed:${ticketId}`,
      `${QUOTA_WAIT_NOTIFIED_PREFIX}${ticketId}`,
    ])
    clearTicketStalled(c, ticketId)
    addSubscription(c.db, ticketId, thread)
    clearSnoozeInTx(c, 'ticket', ticketId, { by: by.login, reason: 'reopened' })
    journal(
      c,
      'ticket.reopened',
      { ticketId },
      { by: by.login, ...(row.archived ? { fromArchived: true } : {}) },
    )
    notePhase(c, ticketId)
    return 'reopened'
  })
}

export async function runCancel(c: Ctx, payload: { assignmentId: string }) {
  await c.executor.cancel(payload.assignmentId)
}

// §12 L4: on open, nothing is running in this process. Assignments that were running end
// as host_restarted: accepted ones resume their session with a recovery note, the rest start
// the same turn over. Pending ones whose launch effect already fired are relaunched.
export function reconcile(c: Ctx) {
  tx(c.db, () => {
    const reclaimedClaims = reclaimAllActiveEffectClaims(c.db)
    if (reclaimedClaims > 0) {
      journal(c, 'effect.claims_reclaimed', {}, { count: reclaimedClaims })
    }
    const activeRoleRows = listStateByPrefix(c.db, 'role_session_active:')
    deleteStateByPrefix(c.db, 'role_session_active:')
    deleteStateByPrefix(c.db, WORKER_SLOT_PREFIX)
    deleteStateByPrefix(c.db, WORKER_SLOT_WAIT_PREFIX)
    const running = listRunningAssignments(c.db)
    // Single-process: nothing outlives a restart, so every running assignment is recovered here.
    for (const a of running) {
      markAssignmentEnded(c.db, a.id, 'host_restarted', null)
      const resume = !!(a.accepted && a.sessionRef)
      journal(c, 'assignment.recovered', { ticketId: a.ticketId, assignmentId: a.id }, { resume })
      if (!liveTicket(c, a.ticketId)) continue
      const newId = resume
        ? createAssignment(
            c,
            a.ticketId,
            'The hub restarted while you were working on this ticket. Check the workspace and continue where you left off.',
            a.context,
            { resumeRef: a.sessionRef!, cause: 'recovery', role: a.role },
          )
        : createAssignment(c, a.ticketId, a.prompt, a.context, { cause: 'recovery', role: a.role })
      const cap = getState(c.db, `assignment_cap:${a.id}`)
      if (cap) setState(c.db, `assignment_cap:${newId}`, cap)
      if (c.roles.length > 0) {
        const cycle = getReviewCycleState(c.db, a.ticketId)
        if (cycle?.reviewAssignmentId === a.id) {
          setStateJson(c.db, `review_cycle:${a.ticketId}`, { ...cycle, reviewAssignmentId: newId })
        } else if (cycle?.reworkAssignmentId === a.id) {
          setStateJson(c.db, `review_cycle:${a.ticketId}`, { ...cycle, reworkAssignmentId: newId })
        }
      }
      notePhase(c, a.ticketId)
    }
    const orphaned = listOrphanedPendingAssignmentIds(c.db)
    for (const assignmentId of orphaned) enqueueEffect(c, 'launch', { assignmentId })

    let recoveredRoles = 0
    if (c.roles.length > 0) {
      for (const row of activeRoleRows) {
        const ticketId = row.key.slice('role_session_active:'.length)
        if (!ticketId || !liveTicket(c, ticketId)) continue
        const p = ticketPlacement(c, ticketId)
        if (p?.mode !== 'plan') continue
        let parsed: { role?: string; cardKind?: string } = {}
        try {
          parsed = JSON.parse(row.value) as { role?: string; cardKind?: string }
        } catch {
          parsed = {}
        }
        const targetRole = parsed.role || p.role
        if (!targetRole) continue
        if (hasState(c.db, `ticket_stopped:${ticketId}`)) continue
        if (hasState(c.db, `role_final_report:${ticketId}`)) continue
        if (hasActiveAssignment(c.db, ticketId)) continue
        if (hasPendingRoleCardEffect(c.db, ticketId)) continue
        c.hooks?.enqueueRoleCard?.(c, {
          kind: 'recovery',
          ticketId,
          role: targetRole,
          ...(typeof p.planId === 'number' ? { planId: p.planId } : {}),
          recoveredAt: c.now(),
          reason: 'host_restarted',
        })
        journal(
          c,
          'role.recovered',
          { ticketId },
          {
            role: targetRole,
            ...(parsed.cardKind ? { previousCard: parsed.cardKind } : {}),
            ...(typeof p.planId === 'number' ? { planId: p.planId } : {}),
          },
        )
        notePhase(c, ticketId)
        recoveredRoles += 1
      }
    }

    const deferredRows = listStateByPrefix(c.db, 'ticket_deferred_start:')
    for (const row of deferredRows) {
      const tid = row.key.slice('ticket_deferred_start:'.length)
      if (tid && tryStartDeferredTicket(c, tid, 'reconciled')) {
        notePhase(c, tid)
      }
    }
    journal(
      c,
      'hub.reconciled',
      {},
      {
        recovered: running.length,
        relaunched: orphaned.length,
        ...(recoveredRoles > 0 ? { recoveredRoles } : {}),
        ...(reclaimedClaims > 0 ? { reclaimedClaims } : {}),
      },
    )
  })
}

export function sweepAutoArchive(c: Ctx): number {
  const ttl = c.timing.autoArchiveAfterMs
  if (!(ttl > 0)) return 0
  const candidateIds = listAutoArchiveCandidateIds(c.db, c.now() - ttl)
  if (candidateIds.length === 0) return 0
  return tx(c.db, () => {
    let archived = 0
    for (const ticketId of candidateIds) {
      const lifecycle = getTicketLifecycle(c.db, ticketId)
      if (!lifecycle || lifecycle.ended === null || lifecycle.archived !== null) continue
      archiveTicketRecord(c, ticketId, { by: 'system', at: c.now(), reason: 'auto_archive_ttl' })
      journal(c, 'ticket.auto_archived', { ticketId }, { afterMs: ttl })
      archived++
    }
    return archived
  })
}
