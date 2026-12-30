// Pasted image attachments: the client API validates them at the boundary and stores one copy
// on disk (`<hub data dir>/attachments/`). They travel in `trigger.meta.images` with base64 data
// (so any client can render them from conversation messages), and workers get the on-disk paths
// through `context.json` like `@file` attachments (see `files.ts`).
import { randomUUID } from 'node:crypto'
import { mkdir, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises'
import { dirname, join, resolve, sep } from 'node:path'
import { isPathInside } from './path-guard.ts'

export interface ImageAttachment {
  /** Base64 of the original image bytes — carried in triggers and conversation messages. */
  data: string
  mimeType: string
  bytes: number
  /** Absolute path of the stored copy on the hub host; workers read this. */
  path?: string
}

export const MAX_IMAGES_PER_MESSAGE = 6
export const MAX_IMAGE_BYTES = 4 << 20 // 4 MiB decoded per image
export const MAX_IMAGE_TOTAL_BYTES = 12 << 20 // 12 MiB decoded across one message

// Carries decoded buffers from `parseImageInput` to `saveImageAttachments` without
// changing the external `ImageAttachment` JSON shape or decoding base64 twice.
const decodedBuffers = new WeakMap<ImageAttachment, Buffer>()

const MIME_EXT: Record<string, string> = {
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/gif': 'gif',
  'image/webp': 'webp',
}

export function imageExtension(mimeType: string): string {
  return MIME_EXT[mimeType] ?? 'bin'
}

function sniffImageMime(buf: Buffer): string | undefined {
  if (buf.length >= 8 && buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47)
    return 'image/png'
  if (buf.length >= 3 && buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'image/jpeg'
  if (buf.length >= 6 && /^GIF8[79]a/.test(buf.toString('ascii', 0, 6))) return 'image/gif'
  if (
    buf.length >= 12 &&
    buf.toString('ascii', 0, 4) === 'RIFF' &&
    buf.toString('ascii', 8, 12) === 'WEBP'
  )
    return 'image/webp'
  return undefined
}

function validateImageBuffer(
  buf: Buffer,
  claimedMimeType: string | undefined,
  index: number,
): { mimeType: string; bytes: number } {
  if (buf.length === 0) throw new Error(`image ${index + 1}: empty`)
  if (buf.length > MAX_IMAGE_BYTES)
    throw new Error(`image ${index + 1}: too large (max ${MAX_IMAGE_BYTES >> 20} MiB)`)
  const sniffed = sniffImageMime(buf)
  if (!sniffed)
    throw new Error(`image ${index + 1}: unsupported image type (png, jpeg, gif, webp only)`)
  if (claimedMimeType && claimedMimeType !== sniffed)
    throw new Error(`image ${index + 1}: mime type does not match the image bytes`)
  return { mimeType: sniffed, bytes: buf.length }
}

type DecodeBase64Result = { ok: true; buf: Buffer } | { ok: false; reason: 'invalid' | 'too_large' }

function decodeStrictBase64(data: string, maxBytes: number): DecodeBase64Result {
  if (data.length === 0 || data.length % 4 !== 0) return { ok: false, reason: 'invalid' }
  const pad = data.endsWith('==') ? 2 : data.endsWith('=') ? 1 : 0
  const expectedLen = (data.length * 3) / 4 - pad
  if (expectedLen > maxBytes) return { ok: false, reason: 'too_large' }
  // Reject any non-ASCII characters (Buffer.from('base64') truncates UTF-16 code units mod 256).
  if (Buffer.byteLength(data, 'utf8') !== data.length) return { ok: false, reason: 'invalid' }
  const expectedEqIdx = pad === 0 ? -1 : data.length - pad
  if (data.indexOf('=') !== expectedEqIdx) return { ok: false, reason: 'invalid' }
  if (data.includes('-') || data.includes('_')) return { ok: false, reason: 'invalid' }
  const buf = Buffer.from(data, 'base64')
  if (buf.length !== expectedLen) return { ok: false, reason: 'invalid' }
  return { ok: true, buf }
}

// Validate one client-supplied image ({data: base64, mimeType}); the sniffed magic bytes are
// authoritative — the claimed mime type must agree. Throws with a user-facing message.
export function parseImageInput(raw: unknown, index: number): ImageAttachment {
  if (!raw || typeof raw !== 'object') throw new Error(`image ${index + 1}: must be an object`)
  const obj = raw as { data?: unknown }
  if (typeof obj.data !== 'string' || obj.data.length === 0)
    throw new Error(`image ${index + 1}: data must be base64`)
  const data = obj.data
  const decoded = decodeStrictBase64(data, MAX_IMAGE_BYTES)
  if (!decoded.ok) {
    if (decoded.reason === 'too_large') {
      throw new Error(`image ${index + 1}: too large (max ${MAX_IMAGE_BYTES >> 20} MiB)`)
    }
    throw new Error(`image ${index + 1}: data is not valid base64`)
  }
  const buf = decoded.buf
  const claimed =
    typeof (raw as { mimeType?: unknown }).mimeType === 'string'
      ? (raw as { mimeType?: string }).mimeType
      : undefined
  const { mimeType, bytes } = validateImageBuffer(buf, claimed, index)
  const attachment: ImageAttachment = { data, mimeType, bytes }
  decodedBuffers.set(attachment, buf)
  return attachment
}

export function parseImagesInput(raw: unknown): ImageAttachment[] {
  if (raw === undefined || raw === null) return []
  if (!Array.isArray(raw)) throw new Error('images must be an array')
  if (raw.length > MAX_IMAGES_PER_MESSAGE)
    throw new Error(`at most ${MAX_IMAGES_PER_MESSAGE} images per message`)
  const images = raw.map((item, i) => parseImageInput(item, i))
  const total = images.reduce((sum, img) => sum + img.bytes, 0)
  if (total > MAX_IMAGE_TOTAL_BYTES)
    throw new Error(`images together are too large (max ${MAX_IMAGE_TOTAL_BYTES >> 20} MiB)`)
  return images
}

function assertAttachmentDirInsideRoot(dir: string, rootDir: string): string {
  const resolvedDir = resolve(dir)
  const resolvedRoot = resolve(rootDir)
  if (resolvedDir === resolvedRoot || !isPathInside(resolvedDir, resolvedRoot)) {
    throw new Error('attachment directory escapes attachments root')
  }
  return resolvedDir
}

// Persist the decoded bytes once; the returned attachments carry the absolute `path` workers read.
export async function saveImageAttachments(
  images: ImageAttachment[],
  dir: string,
  baseName: string,
  rootDir?: string,
): Promise<ImageAttachment[]> {
  const targetDir =
    rootDir !== undefined ? assertAttachmentDirInsideRoot(dir, rootDir) : resolve(dir)
  if (!images.length) return images
  await mkdir(targetDir, { recursive: true })
  const safeBase =
    /^[A-Za-z0-9._-]{1,100}$/.test(baseName) && baseName !== '.' && baseName !== '..'
      ? baseName
      : randomUUID()
  return Promise.all(
    images.map(async (img, i) => {
      const file = join(targetDir, `${safeBase}-${i}.${imageExtension(img.mimeType)}`)
      const buf = decodedBuffers.get(img) ?? Buffer.from(img.data, 'base64')
      await writeFile(file, buf)
      decodedBuffers.delete(img)
      return { ...img, path: file }
    }),
  )
}

interface AcceptedPluginImage {
  index: number
  buf: Buffer
  attachment: ImageAttachment
}

// Validate and ingest images reported by an external `sa-ext/v1` plugin channel event.
// Confines file paths strictly inside `pluginDataDir`, enforces size and magic-byte limits,
// writes validated image buffers into `attachmentsDir`, and cleans up consumed staging files
// under `<pluginDataDir>/inbox-media/`. Bad images are skipped with a warning log so one
// malformed or unwritable attachment never drops the person's message.
export async function resolvePluginEventImages(
  rawImages: readonly { data?: string; path?: string; mimeType?: string }[] | undefined,
  opts: {
    pluginDataDir?: string
    attachmentsDir?: string
    requestId: string
    log?: (entry: Record<string, unknown>) => void
  },
): Promise<ImageAttachment[]> {
  if (!rawImages || rawImages.length === 0) return []
  const accepted: AcceptedPluginImage[] = []
  const stagingToClean: { file: string; parentDir: string; inboxRoot: string }[] = []
  let totalBytes = 0
  let resolvedRoot: string | undefined
  let inboxRoot: string | undefined
  if (opts.pluginDataDir) {
    try {
      resolvedRoot = await realpath(opts.pluginDataDir)
      inboxRoot = join(resolvedRoot, 'inbox-media')
    } catch {
      resolvedRoot = undefined
      inboxRoot = undefined
    }
  }

  for (let i = 0; i < Math.min(rawImages.length, MAX_IMAGES_PER_MESSAGE); i += 1) {
    const raw = rawImages[i]
    try {
      let entry: AcceptedPluginImage
      let cleanupEntry: { file: string; parentDir: string; inboxRoot: string } | undefined
      if (raw?.path) {
        if (!resolvedRoot) throw new Error('plugin data directory unavailable')
        const target = await realpath(raw.path)
        if (target === resolvedRoot || !target.startsWith(resolvedRoot + sep)) {
          throw new Error('image path escapes plugin data directory')
        }
        const st = await stat(target)
        if (!st.isFile() || st.size <= 0) throw new Error('image path is not a non-empty file')
        if (st.size > MAX_IMAGE_BYTES)
          throw new Error(`image too large (max ${MAX_IMAGE_BYTES >> 20} MiB)`)
        const buf = await readFile(target)
        const claimed = typeof raw.mimeType === 'string' ? raw.mimeType : undefined
        const { mimeType, bytes } = validateImageBuffer(buf, claimed, i)
        if (totalBytes + bytes > MAX_IMAGE_TOTAL_BYTES) {
          throw new Error(`images together exceed ${MAX_IMAGE_TOTAL_BYTES >> 20} MiB`)
        }
        const isInboxStaging = Boolean(inboxRoot && target.startsWith(inboxRoot + sep))
        entry = {
          index: i,
          buf,
          attachment: { data: buf.toString('base64'), mimeType, bytes },
        }
        if (isInboxStaging && inboxRoot) {
          cleanupEntry = { file: target, parentDir: dirname(target), inboxRoot }
        }
      } else if (raw?.data) {
        const validated = parseImageInput(
          { data: raw.data, ...(raw.mimeType ? { mimeType: raw.mimeType } : {}) },
          i,
        )
        if (totalBytes + validated.bytes > MAX_IMAGE_TOTAL_BYTES) {
          throw new Error(`images together exceed ${MAX_IMAGE_TOTAL_BYTES >> 20} MiB`)
        }
        const buf = decodedBuffers.get(validated) ?? Buffer.from(validated.data, 'base64')
        decodedBuffers.delete(validated)
        entry = { index: i, buf, attachment: validated }
      } else {
        throw new Error('image requires data or path')
      }
      accepted.push(entry)
      totalBytes += entry.attachment.bytes
      if (cleanupEntry) stagingToClean.push(cleanupEntry)
    } catch (err) {
      opts.log?.({
        kind: 'plugin.image_skipped',
        requestId: opts.requestId,
        index: i,
        reason: err instanceof Error ? err.message : String(err),
      })
    }
  }

  if (accepted.length === 0) return []
  let result: ImageAttachment[] = []
  try {
    if (opts.attachmentsDir) {
      const rawSafeId = opts.requestId
        .replace(/[^A-Za-z0-9._-]/g, '_')
        .replace(/^_+|_+$/g, '')
        .slice(0, 80)
      const safeId =
        !rawSafeId || rawSafeId === '.' || rawSafeId === '..' ? randomUUID() : rawSafeId
      try {
        const destDir = assertAttachmentDirInsideRoot(
          join(opts.attachmentsDir, safeId),
          opts.attachmentsDir,
        )
        await mkdir(destDir, { recursive: true })
        const settled = await Promise.all(
          accepted.map(async (item, i): Promise<ImageAttachment | undefined> => {
            const file = join(destDir, `${safeId}-${i}.${imageExtension(item.attachment.mimeType)}`)
            try {
              await writeFile(file, item.buf)
              return { ...item.attachment, path: file }
            } catch (err) {
              opts.log?.({
                kind: 'plugin.image_skipped',
                requestId: opts.requestId,
                index: item.index,
                reason: err instanceof Error ? err.message : String(err),
              })
              return undefined
            }
          }),
        )
        result = settled.filter((img): img is ImageAttachment => img !== undefined)
      } catch (err) {
        opts.log?.({
          kind: 'plugin.image_skipped',
          requestId: opts.requestId,
          reason: err instanceof Error ? err.message : String(err),
        })
        result = []
      }
    } else {
      result = accepted.map((item) => item.attachment)
    }
  } finally {
    for (const entry of stagingToClean) {
      try {
        await rm(entry.file, { force: true })
        if (
          entry.parentDir !== entry.inboxRoot &&
          entry.parentDir.startsWith(entry.inboxRoot + sep)
        ) {
          await rm(entry.parentDir, { recursive: true, force: true })
        }
      } catch {
        // Best-effort cleanup; plugin also prunes expired staging directories.
      }
    }
  }
  return result
}
