// SQLite repository for per-ticket Git ref checkpoints.
import type { CheckpointKind, CheckpointView } from '../../protocol/assignment.ts'
import type { Db } from '../store/db.ts'

export const MAX_CHECKPOINTS_PER_TICKET = 100

export interface CheckpointRow {
  id: string
  ticketId: string
  assignmentId: string | null
  ref: string
  commitSha: string
  treeSha: string
  workspaceDir: string
  kind: CheckpointKind
  filesChanged: boolean | null
  createdAt: number
}

interface RawCheckpointRow {
  id: string
  ticket_id: string
  assignment_id: string | null
  ref: string
  commit_sha: string
  tree_sha: string
  workspace_dir: string
  kind: string
  files_changed: number | null
  created_at: number
}

function mapRow(r: RawCheckpointRow): CheckpointRow {
  return {
    id: r.id,
    ticketId: r.ticket_id,
    assignmentId: r.assignment_id,
    ref: r.ref,
    commitSha: r.commit_sha,
    treeSha: r.tree_sha,
    workspaceDir: r.workspace_dir,
    kind: r.kind === 'pre_rewind' ? 'pre_rewind' : 'turn',
    filesChanged: r.files_changed === null ? null : r.files_changed !== 0,
    createdAt: r.created_at,
  }
}

export function toCheckpointView(row: CheckpointRow): CheckpointView {
  return {
    id: row.id,
    ticketId: row.ticketId,
    ...(row.assignmentId ? { assignmentId: row.assignmentId } : {}),
    ref: row.ref,
    kind: row.kind,
    ...(row.filesChanged !== null ? { filesChanged: row.filesChanged } : {}),
    createdAt: row.createdAt,
  }
}

export function insertCheckpoint(
  db: Db,
  row: {
    id: string
    ticketId: string
    assignmentId?: string | null
    ref: string
    commitSha: string
    treeSha: string
    workspaceDir: string
    kind: CheckpointKind
    filesChanged?: boolean | null
    createdAt: number
  },
): void {
  db.prepare(
    `INSERT OR IGNORE INTO checkpoint (
      id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, created_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).run(
    row.id,
    row.ticketId,
    row.assignmentId ?? null,
    row.ref,
    row.commitSha,
    row.treeSha,
    row.workspaceDir,
    row.kind,
    row.filesChanged === undefined || row.filesChanged === null ? null : row.filesChanged ? 1 : 0,
    row.createdAt,
  )
}

export function updateCheckpointFilesChanged(db: Db, id: string, filesChanged: boolean): void {
  db.prepare('UPDATE checkpoint SET files_changed = ? WHERE id = ?').run(filesChanged ? 1 : 0, id)
}

export function listTicketCheckpoints(
  db: Db,
  ticketId: string,
  limit = MAX_CHECKPOINTS_PER_TICKET,
): CheckpointRow[] {
  const rows = db
    .prepare(
      `SELECT id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, created_at
       FROM checkpoint
       WHERE ticket_id = ?
       ORDER BY created_at DESC, id DESC
       LIMIT ?`,
    )
    .all(ticketId, limit) as unknown as RawCheckpointRow[]
  return rows.map(mapRow)
}

export function getTicketCheckpoint(
  db: Db,
  ticketId: string,
  checkpointId: string,
): CheckpointRow | undefined {
  const row = db
    .prepare(
      `SELECT id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, created_at
       FROM checkpoint
       WHERE ticket_id = ? AND id = ?`,
    )
    .get(ticketId, checkpointId) as unknown as RawCheckpointRow | undefined
  return row ? mapRow(row) : undefined
}

export function pruneExcessCheckpoints(
  db: Db,
  ticketId: string,
  maxKeep = MAX_CHECKPOINTS_PER_TICKET,
): CheckpointRow[] {
  const excess = db
    .prepare(
      `SELECT id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, created_at
       FROM checkpoint
       WHERE ticket_id = ?
       ORDER BY created_at DESC, id DESC
       LIMIT -1 OFFSET ?`,
    )
    .all(ticketId, maxKeep) as unknown as RawCheckpointRow[]
  if (excess.length === 0) return []
  const del = db.prepare('DELETE FROM checkpoint WHERE id = ?')
  for (const row of excess) {
    del.run(row.id)
  }
  return excess.map(mapRow)
}
