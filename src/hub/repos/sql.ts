export const DEFAULT_IN_CHUNK_SIZE = 400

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
