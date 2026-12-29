// Hub checkpoint listing, retention cleanup, and workspace rewind orchestration.
import {
  isSecretDataClass,
  type CheckpointDiffFile,
  type CheckpointView,
  type ProjectWorkspace,
} from '../../protocol/assignment.ts'
import { hasActiveAssignment } from '../repos/assignments.ts'
import {
  MAX_CHECKPOINTS_PER_TICKET,
  getTicketCheckpoint,
  insertCheckpoint,
  listTicketCheckpoints,
  pruneExcessCheckpoints,
  toCheckpointView,
  type CheckpointRow,
} from '../repos/checkpoints.ts'
import { getTicketMeta, getTicketPlacementRaw, type TicketPlacement } from '../repos/tickets.ts'
import { isSensitiveFilePath } from '../shared/path-guard.ts'
import { projectWorkspaceOf } from '../shared/projects.ts'
import { tx } from '../store/db.ts'
import { journal } from '../store/journal.ts'
import type { Ctx } from './context.ts'

export type ListCheckpointsResult =
  | {
      ok: true
      ticketId: string
      isGitWorkspace: boolean
      hasUncommittedChanges: boolean
      checkpoints: CheckpointView[]
    }
  | { ok: false; status: number; error: string }

export type RewindTicketResult =
  | {
      ok: true
      ticketId: string
      restoredCheckpoint: CheckpointView
      safetyCheckpoint: CheckpointView
    }
  | { ok: false; status: number; error: string }

export type DiffCheckpointResult =
  | {
      ok: true
      ticketId: string
      checkpointId: string
      files: CheckpointDiffFile[]
      totalAdditions: number
      totalDeletions: number
      truncated: boolean
    }
  | { ok: false; status: number; error: string }

function resolveTicketWorkspace(
  c: Ctx,
  placement: TicketPlacement | undefined,
): ProjectWorkspace | undefined {
  if (placement?.workspace) return placement.workspace
  if (placement?.project && c.projects) {
    const project = c.projects.find((p) => p.name === placement.project)
    if (project) return projectWorkspaceOf(project)
  }
  return undefined
}

export function schedulePrunedRefCleanup(c: Ctx, pruned: CheckpointRow[]): Promise<void> {
  if (pruned.length === 0 || !c.executor.deleteCheckpointRefs) return Promise.resolve()
  const byDir = new Map<string, string[]>()
  for (const row of pruned) {
    const list = byDir.get(row.workspaceDir) ?? []
    list.push(row.ref)
    byDir.set(row.workspaceDir, list)
  }
  const tasks: Promise<void>[] = []
  for (const [workspaceDir, refs] of byDir) {
    tasks.push(c.executor.deleteCheckpointRefs({ workspaceDir, refs }).catch(() => {}))
  }
  return Promise.all(tasks).then(() => undefined)
}

export async function listTicketCheckpointsView(
  c: Ctx,
  ticketId: string,
  by: { login: string; admin: boolean; scope?: string },
): Promise<ListCheckpointsResult> {
  const snapshot = tx(c.db, () => {
    const row = getTicketMeta(c.db, ticketId)
    if (!row) return { ok: false as const, status: 404, error: 'no such ticket' }
    const placement = getTicketPlacementRaw<TicketPlacement>(c.db, ticketId) ?? undefined
    const canRead = by.admin || by.scope === 'readonly_debug' || placement?.initiator === by.login
    if (!canRead) {
      return {
        ok: false as const,
        status: 403,
        error: 'only the person who asked or an admin can view checkpoints',
      }
    }
    const rows = listTicketCheckpoints(c.db, ticketId, MAX_CHECKPOINTS_PER_TICKET)
    return {
      ok: true as const,
      shortName: row.shortName,
      placement,
      rows,
    }
  })
  if (!snapshot.ok) return snapshot

  const workspace = resolveTicketWorkspace(c, snapshot.placement)
  const latestWorkspaceDir = snapshot.rows[0]?.workspaceDir
  const gitInfo = c.executor.inspectWorkspaceGit
    ? await c.executor.inspectWorkspaceGit({
        shortName: snapshot.shortName,
        workspace,
        ...(latestWorkspaceDir ? { workspaceDir: latestWorkspaceDir } : {}),
      })
    : {
        isGitWorkspace: snapshot.rows.length > 0,
        hasUncommittedChanges: false,
      }

  const redactPrompt =
    isSecretDataClass(snapshot.placement?.dataClass) && (!by.admin || by.scope === 'readonly_debug')

  return {
    ok: true,
    ticketId,
    isGitWorkspace: gitInfo.isGitWorkspace,
    hasUncommittedChanges: gitInfo.hasUncommittedChanges,
    checkpoints: snapshot.rows.map((row) =>
      toCheckpointView(redactPrompt ? { ...row, promptSnippet: null } : row),
    ),
  }
}

export async function diffTicketCheckpoint(
  c: Ctx,
  ticketId: string,
  checkpointId: string,
  by: { login: string; admin: boolean; scope?: string },
): Promise<DiffCheckpointResult> {
  const precheck = tx(c.db, () => {
    const row = getTicketMeta(c.db, ticketId)
    if (!row) return { ok: false as const, status: 404, error: 'no such ticket' }
    const placement = getTicketPlacementRaw<TicketPlacement>(c.db, ticketId) ?? undefined
    const canRead = by.scope !== 'readonly_debug' && (by.admin || placement?.initiator === by.login)
    if (!canRead) {
      return {
        ok: false as const,
        status: 403,
        error: 'only the person who asked or an admin can view checkpoint diffs',
      }
    }
    if (isSecretDataClass(placement?.dataClass) && !by.admin) {
      return {
        ok: false as const,
        status: 403,
        error: 'checkpoint diff is restricted to admins on secret data-class tickets',
      }
    }
    const target = getTicketCheckpoint(c.db, ticketId, checkpointId)
    if (!target) {
      return {
        ok: false as const,
        status: 404,
        error: `checkpoint not found: ${checkpointId}`,
      }
    }
    return { ok: true as const, target }
  })
  if (!precheck.ok) return precheck

  if (!c.executor.diffCheckpoint) {
    return { ok: false, status: 501, error: 'checkpoint diff is not supported by this executor' }
  }

  const diffRes = await c.executor.diffCheckpoint({
    workspaceDir: precheck.target.workspaceDir,
    ref: precheck.target.ref,
  })
  if (!diffRes.ok) {
    return { ok: false, status: 500, error: diffRes.error }
  }

  const files = by.admin ? diffRes.files : diffRes.files.filter((f) => !isSensitiveFilePath(f.path))
  const totalAdditions = by.admin
    ? diffRes.totalAdditions
    : files.reduce((sum, f) => sum + f.additions, 0)
  const totalDeletions = by.admin
    ? diffRes.totalDeletions
    : files.reduce((sum, f) => sum + f.deletions, 0)

  return {
    ok: true,
    ticketId,
    checkpointId: precheck.target.id,
    files,
    totalAdditions,
    totalDeletions,
    truncated: diffRes.truncated,
  }
}

export async function rewindTicketWorkspace(
  c: Ctx,
  ticketId: string,
  checkpointId: string | undefined,
  by: { login: string; admin: boolean },
): Promise<RewindTicketResult> {
  const precheck = tx(c.db, () => {
    const row = getTicketMeta(c.db, ticketId)
    if (!row) return { ok: false as const, status: 404, error: 'no such ticket' }
    const placement = getTicketPlacementRaw<TicketPlacement>(c.db, ticketId) ?? undefined
    if (!by.admin && placement?.initiator !== by.login) {
      return {
        ok: false as const,
        status: 403,
        error: 'only the person who asked or an admin can rewind it',
      }
    }
    if (hasActiveAssignment(c.db, ticketId)) {
      return {
        ok: false as const,
        status: 409,
        error: 'cannot rewind while an assignment is running; stop the ticket first',
      }
    }
    const target = checkpointId
      ? getTicketCheckpoint(c.db, ticketId, checkpointId)
      : listTicketCheckpoints(c.db, ticketId, 1)[0]
    if (!target) {
      return {
        ok: false as const,
        status: 404,
        error: checkpointId
          ? `checkpoint not found: ${checkpointId}`
          : 'no checkpoints available for this ticket',
      }
    }
    return {
      ok: true as const,
      shortName: row.shortName,
      placement,
      target,
    }
  })
  if (!precheck.ok) return precheck

  if (!c.executor.captureCheckpoint || !c.executor.rewindCheckpoint) {
    return { ok: false, status: 501, error: 'checkpoints are not supported by this executor' }
  }

  const workspace = resolveTicketWorkspace(c, precheck.placement)
  const safety = await c.executor.captureCheckpoint({
    ticketId,
    shortName: precheck.shortName,
    workspace,
    workspaceDir: precheck.target.workspaceDir,
    kind: 'pre_rewind',
  })
  if (!safety) {
    return {
      ok: false,
      status: 400,
      error: 'checkpoints require a Git workspace',
    }
  }

  // Re-check that no assignment started while capturing the safety checkpoint.
  const stillIdle = tx(c.db, () => !hasActiveAssignment(c.db, ticketId))
  if (!stillIdle) {
    await c.executor
      .deleteCheckpointRefs?.({ workspaceDir: safety.workspaceDir, refs: [safety.ref] })
      .catch(() => {})
    return {
      ok: false,
      status: 409,
      error: 'cannot rewind while an assignment is running; stop the ticket first',
    }
  }

  const rewindRes = await c.executor.rewindCheckpoint({
    workspaceDir: precheck.target.workspaceDir,
    ref: precheck.target.ref,
  })
  if (!rewindRes.ok) {
    await c.executor
      .deleteCheckpointRefs?.({ workspaceDir: safety.workspaceDir, refs: [safety.ref] })
      .catch(() => {})
    return { ok: false, status: 500, error: rewindRes.error }
  }

  const safetyRow: CheckpointRow = {
    id: safety.id,
    ticketId,
    assignmentId: null,
    ref: safety.ref,
    commitSha: safety.commitSha,
    treeSha: safety.treeSha,
    workspaceDir: safety.workspaceDir,
    kind: 'pre_rewind',
    filesChanged: null,
    changedFileCount: null,
    promptSnippet: null,
    createdAt: safety.createdAt,
  }

  const pruned = tx(c.db, () => {
    insertCheckpoint(c.db, safetyRow)
    const removed = pruneExcessCheckpoints(c.db, ticketId, MAX_CHECKPOINTS_PER_TICKET)
    journal(
      c,
      'ticket.rewound',
      { ticketId },
      {
        by: by.login,
        checkpointId: precheck.target.id,
        ref: precheck.target.ref,
        safetyCheckpointId: safety.id,
      },
    )
    return removed
  })

  await schedulePrunedRefCleanup(c, pruned)
  c.notifyChange?.({ kind: 'hub.changed' })

  return {
    ok: true,
    ticketId,
    restoredCheckpoint: toCheckpointView(precheck.target),
    safetyCheckpoint: toCheckpointView(safetyRow),
  }
}
