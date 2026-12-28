// Bounded async file-reading and UTF-8 boundary helpers for archive inspection.
import type { FileHandle } from 'node:fs/promises'

export function isFsNotFound(err: unknown): boolean {
  const code = (err as NodeJS.ErrnoException | null)?.code
  return code === 'ENOENT' || code === 'ENOTDIR'
}

export async function readHandleRange(
  handle: FileHandle,
  offset: number,
  length: number,
): Promise<Buffer> {
  if (length <= 0) return Buffer.alloc(0)
  const buf = Buffer.allocUnsafe(length)
  let totalRead = 0
  while (totalRead < length) {
    const { bytesRead } = await handle.read(buf, totalRead, length - totalRead, offset + totalRead)
    if (bytesRead === 0) break
    totalRead += bytesRead
  }
  return totalRead === length ? buf : buf.subarray(0, totalRead)
}

export function trimLeadingIncompleteUtf8(buf: Buffer): Buffer {
  let start = 0
  const maxSkip = Math.min(3, buf.length)
  while (start < maxSkip && (buf[start] & 0xc0) === 0x80) {
    start++
  }
  return start === 0 ? buf : buf.subarray(start)
}

export function trimTrailingIncompleteUtf8(buf: Buffer): Buffer {
  if (buf.length === 0) return buf
  const minIdx = Math.max(0, buf.length - 4)
  for (let i = buf.length - 1; i >= minIdx; i--) {
    const b = buf[i]
    if ((b & 0xc0) === 0x80) continue
    let expected = 1
    if ((b & 0x80) === 0) expected = 1
    else if ((b & 0xe0) === 0xc0) expected = 2
    else if ((b & 0xf0) === 0xe0) expected = 3
    else if ((b & 0xf8) === 0xf0) expected = 4
    const available = buf.length - i
    return available < expected ? buf.subarray(0, i) : buf
  }
  return buf
}
