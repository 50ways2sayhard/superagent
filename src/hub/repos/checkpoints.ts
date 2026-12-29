// SQLite repository for per-ticket Git ref checkpoints.
import type { CheckpointKind, CheckpointView } from '../../protocol/assignment.ts'
import type { Db } from '../store/db.ts'

export const MAX_CHECKPOINTS_PER_TICKET = 100
const MAX_PROMPT_SNIPPET_LEN = 120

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
  changedFileCount: number | null
  promptSnippet: string | null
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
  changed_file_count: number | null
  assignment_prompt?: string | null
  assignment_context?: string | null
  created_at: number
}

const IGNORED_PROMPT_SNIPPET_SOURCES = new Set([
  'decision_log',
  'file',
  'memory_confirmed',
  'memory_note',
])

export function extractPromptSnippet(
  prompt: string | null | undefined,
  contextJson: string | null | undefined,
): string | null {
  let raw = ''
  if (contextJson) {
    try {
      const parsed = JSON.parse(contextJson) as unknown
      if (Array.isArray(parsed)) {
        let superagentFallback = ''
        for (let i = parsed.length - 1; i >= 0; i--) {
          const entry = parsed[i] as { source?: unknown; text?: unknown } | null
          if (!entry || typeof entry !== 'object') continue
          const source = typeof entry.source === 'string' ? entry.source : ''
          if (IGNORED_PROMPT_SNIPPET_SOURCES.has(source)) continue
          const text = typeof entry.text === 'string' ? entry.text.trim() : ''
          if (!text) continue
          if (source === 'superagent') {
            if (!superagentFallback) superagentFallback = text
            continue
          }
          raw = text
          break
        }
        if (!raw && superagentFallback) {
          raw = superagentFallback
        }
      }
    } catch {
      // Fall back to prompt column below.
    }
  }
  if (!raw && typeof prompt === 'string') {
    raw = prompt.trim()
  }
  const normalized = raw.replace(/\s+/g, ' ').trim()
  if (!normalized) return null
  if (normalized.length <= MAX_PROMPT_SNIPPET_LEN) return normalized
  return `${normalized.slice(0, MAX_PROMPT_SNIPPET_LEN - 1).trimEnd()}…`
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
    changedFileCount:
      typeof r.changed_file_count === 'number' && Number.isInteger(r.changed_file_count)
        ? r.changed_file_count
        : null,
    promptSnippet: extractPromptSnippet(r.assignment_prompt, r.assignment_context),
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
    ...(row.changedFileCount !== null ? { changedFileCount: row.changedFileCount } : {}),
    ...(row.promptSnippet ? { promptSnippet: row.promptSnippet } : {}),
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
    changedFileCount?: number | null
    createdAt: number
  },
): void {
  db.prepare(
    `INSERT OR IGNORE INTO checkpoint (
      id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, changed_file_count, created_at
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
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
    row.changedFileCount ?? null,
    row.createdAt,
  )
}

export function updateCheckpointFilesChanged(
  db: Db,
  id: string,
  filesChanged: boolean,
  changedFileCount?: number | null,
): void {
  if (changedFileCount !== undefined) {
    db.prepare('UPDATE checkpoint SET files_changed = ?, changed_file_count = ? WHERE id = ?').run(
      filesChanged ? 1 : 0,
      changedFileCount,
      id,
    )
    return
  }
  db.prepare('UPDATE checkpoint SET files_changed = ? WHERE id = ?').run(filesChanged ? 1 : 0, id)
}

export function listTicketCheckpoints(
  db: Db,
  ticketId: string,
  limit = MAX_CHECKPOINTS_PER_TICKET,
): CheckpointRow[] {
  const rows = db
    .prepare(
      `SELECT c.id, c.ticket_id, c.assignment_id, c.ref, c.commit_sha, c.tree_sha, c.workspace_dir,
              c.kind, c.files_changed, c.changed_file_count, c.created_at,
              a.prompt AS assignment_prompt, a.context AS assignment_context
       FROM checkpoint c
       LEFT JOIN assignment a ON a.id = c.assignment_id
       WHERE c.ticket_id = ?
       ORDER BY c.created_at DESC, c.id DESC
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
      `SELECT c.id, c.ticket_id, c.assignment_id, c.ref, c.commit_sha, c.tree_sha, c.workspace_dir,
              c.kind, c.files_changed, c.changed_file_count, c.created_at,
              a.prompt AS assignment_prompt, a.context AS assignment_context
       FROM checkpoint c
       LEFT JOIN assignment a ON a.id = c.assignment_id
       WHERE c.ticket_id = ? AND c.id = ?`,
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
      `SELECT id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, changed_file_count, created_at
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
