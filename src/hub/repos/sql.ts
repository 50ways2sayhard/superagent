import { cleanGitDiffTargets, type GitDiffTarget } from '../../protocol/git-diff.ts'

export const DEFAULT_IN_CHUNK_SIZE = 400

export function parseExtractedDiffTargetRows(
  rows: readonly { diff_targets: string | null }[],
): GitDiffTarget[] {
  const out: GitDiffTarget[] = []
  for (const row of rows) {
    if (!row.diff_targets) continue
    try {
      const parsed = JSON.parse(row.diff_targets) as unknown
      for (const t of cleanGitDiffTargets(parsed)) {
        out.push(t)
      }
    } catch {
      // Skip malformed diffTargets JSON.
    }
  }
  return out
}

export function forEachIdChunk<T>(
  ids: readonly T[],
  predicate: (id: T) => boolean,
  run: (chunk: T[], placeholders: string) => void,
  chunkSize = DEFAULT_IN_CHUNK_SIZE,
): void {
  const unique = [...new Set(ids.filter(predicate))]
  if (unique.length === 0) return
  for (let i = 0; i < unique.length; i += chunkSize) {
    const chunk = unique.slice(i, i + chunkSize)
    const placeholders = chunk.map(() => '?').join(', ')
    run(chunk, placeholders)
  }
}

export function forEachStringIdChunk(
  ids: readonly string[],
  run: (chunk: string[], placeholders: string) => void,
  chunkSize = DEFAULT_IN_CHUNK_SIZE,
): void {
  forEachIdChunk(ids, (id) => Boolean(id), run, chunkSize)
}

export function forEachPositiveIntIdChunk(
  ids: readonly number[],
  run: (chunk: number[], placeholders: string) => void,
  chunkSize = DEFAULT_IN_CHUNK_SIZE,
): void {
  forEachIdChunk(ids, (id) => Number.isInteger(id) && id > 0, run, chunkSize)
}
