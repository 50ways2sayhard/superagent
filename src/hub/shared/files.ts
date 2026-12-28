// Read-only path validation and metadata resolution for `@file` mentions.
// Only verified file paths and metadata travel through `context.json` (`ContextItem` with
// `source: 'file'`) and `RoleTicketContext.files`; workers read the files directly on disk.
import { realpath, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { isAbsolute, join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { isPathInside } from './path-guard.ts'
import type { Trigger } from '../../domain/trigger.ts'
import type { ContextItem } from '../../protocol/assignment.ts'

export interface AttachedFile {
  path: string
  resolvedPath?: string
  sizeBytes?: number
  missing?: boolean
  error?: string
}

export interface ResolveAttachedFilesOptions {
  projectRoot?: string
  projectRoots?: string[]
  allowHostPaths: boolean
  gitWorkspace?: boolean
}

function expandHomeTilde(raw: string, home: string): string | null {
  if (raw === '~' || raw === '~/') return home
  if (raw.startsWith('~/')) return join(home, raw.slice(2))
  if (raw.startsWith('~')) return null
  return raw
}

async function resolveRootPath(rawRoot: string, home: string): Promise<string | null> {
  const expanded = expandHomeTilde(rawRoot.trim(), home)
  if (!expanded) return null
  const abs = resolve(expanded)
  try {
    return await realpath(abs)
  } catch {
    return abs
  }
}

function errorCode(e: unknown): string | undefined {
  return (e as { code?: string } | null)?.code
}

async function inspectAttachedFile(rawPath: string, realTarget: string): Promise<AttachedFile> {
  try {
    const st = await stat(realTarget)
    if (!st.isFile()) {
      return { path: rawPath, resolvedPath: realTarget, error: 'path is not a regular file' }
    }
    return {
      path: rawPath,
      resolvedPath: realTarget,
      sizeBytes: st.size,
    }
  } catch (e) {
    const code = errorCode(e)
    if (code === 'ENOENT' || code === 'ENOTDIR')
      return { path: rawPath, resolvedPath: realTarget, missing: true }
    if (code === 'EACCES' || code === 'EPERM')
      return { path: rawPath, resolvedPath: realTarget, error: 'permission denied' }
    return { path: rawPath, resolvedPath: realTarget, error: 'unable to inspect file' }
  }
}

export async function resolveAttachedFiles(
  rawPaths: string[],
  opts: ResolveAttachedFilesOptions,
): Promise<AttachedFile[]> {
  if (!rawPaths.length) return []
  const unique: string[] = []
  const seen = new Set<string>()
  for (const p of rawPaths) {
    const trimmed = p.trim()
    if (!trimmed || seen.has(trimmed)) continue
    seen.add(trimmed)
    unique.push(trimmed)
  }
  if (!unique.length) return []

  const home = homedir()
  const activeRoot = opts.projectRoot ? await resolveRootPath(opts.projectRoot, home) : null
  const allowedRoots: string[] = []
  if (activeRoot) allowedRoots.push(activeRoot)
  for (const r of opts.projectRoots ?? []) {
    const resolved = await resolveRootPath(r, home)
    if (resolved && !allowedRoots.includes(resolved)) allowedRoots.push(resolved)
  }

  return Promise.all(
    unique.map(async (raw): Promise<AttachedFile> => {
      const expanded = expandHomeTilde(raw, home)
      if (expanded === null) {
        return { path: raw, error: 'unsupported tilde path; use ~/...' }
      }
      const isRel = !isAbsolute(expanded)
      if (isRel) {
        let effectiveRoot = activeRoot
        if (!effectiveRoot && !opts.gitWorkspace) {
          if (allowedRoots.length === 1) {
            effectiveRoot = allowedRoots[0]
          } else if (allowedRoots.length > 1) {
            const matchedRoots: string[] = []
            for (const candidateRoot of allowedRoots) {
              const lexical = resolve(candidateRoot, expanded)
              if (!isPathInside(lexical, candidateRoot)) continue
              try {
                const real = await realpath(lexical)
                if (!isPathInside(real, candidateRoot)) continue
                const st = await stat(real)
                if (st.isFile()) matchedRoots.push(candidateRoot)
              } catch {
                // ignore non-existent candidates
              }
            }
            if (matchedRoots.length === 1) effectiveRoot = matchedRoots[0]
          }
        }
        if (!effectiveRoot) {
          if (opts.gitWorkspace) return { path: raw }
          return { path: raw, error: 'relative file path requires an active local project' }
        }
        const lexicalTarget = resolve(effectiveRoot, expanded)
        if (!isPathInside(lexicalTarget, effectiveRoot)) {
          return { path: raw, error: 'path escapes project directory' }
        }
        try {
          const realTarget = await realpath(lexicalTarget)
          if (!isPathInside(realTarget, effectiveRoot)) {
            return { path: raw, error: 'path escapes project directory' }
          }
          return inspectAttachedFile(raw, realTarget)
        } catch (e) {
          const code = errorCode(e)
          if (code === 'ENOENT' || code === 'ENOTDIR') {
            return { path: raw, resolvedPath: lexicalTarget, missing: true }
          }
          if (code === 'EACCES' || code === 'EPERM') {
            return { path: raw, error: 'permission denied' }
          }
          return { path: raw, error: 'unable to inspect file' }
        }
      }

      const lexicalTarget = resolve(expanded)
      let realTarget: string
      try {
        realTarget = await realpath(lexicalTarget)
      } catch (e) {
        const code = errorCode(e)
        if (code === 'EACCES' || code === 'EPERM') {
          if (
            !opts.allowHostPaths &&
            !allowedRoots.some((root) => isPathInside(lexicalTarget, root))
          ) {
            return {
              path: raw,
              error: 'admin permission required for files outside configured projects',
            }
          }
          return { path: raw, error: 'permission denied' }
        }
        if (code === 'ENOENT' || code === 'ENOTDIR') {
          if (
            !opts.allowHostPaths &&
            !allowedRoots.some((root) => isPathInside(lexicalTarget, root))
          ) {
            return {
              path: raw,
              error: 'admin permission required for files outside configured projects',
            }
          }
          return { path: raw, resolvedPath: lexicalTarget, missing: true }
        }
        return { path: raw, error: 'unable to inspect file' }
      }

      if (!opts.allowHostPaths && !allowedRoots.some((root) => isPathInside(realTarget, root))) {
        return {
          path: raw,
          error: 'admin permission required for files outside configured projects',
        }
      }
      return inspectAttachedFile(raw, realTarget)
    }),
  )
}

export function formatAttachedFileContext(file: AttachedFile): string {
  if (file.error) return `[Attached file ${file.path}: unavailable (${file.error})]`
  if (file.missing) return `[Attached file ${file.path}: file not found]`
  if (file.resolvedPath) {
    const sizeLabel = file.sizeBytes !== undefined ? ` (${file.sizeBytes} bytes)` : ''
    const alias = file.resolvedPath !== file.path ? ` (mentioned as ${file.path})` : ''
    return `Attached file: ${file.resolvedPath}${sizeLabel}${alias}. Read it directly with your file tools if needed.`
  }
  return `Attached workspace file: ${file.path}. Read it inside the workspace directory if needed.`
}

export function fileContextItems(trigger: Trigger): ContextItem[] {
  const rawFiles = Array.isArray(trigger.meta.files) ? (trigger.meta.files as AttachedFile[]) : []
  const rawImages = Array.isArray(trigger.meta.images)
    ? (trigger.meta.images as {
        data?: unknown
        mimeType?: unknown
        bytes?: unknown
        path?: unknown
      }[])
    : []
  const images: ContextItem[] = rawImages
    .filter((img) => typeof img.path === 'string' && img.path.length > 0)
    .map((img, i) => {
      const mimeType = typeof img.mimeType === 'string' ? img.mimeType : 'image'
      const bytes = typeof img.bytes === 'number' ? ` (${img.bytes} bytes)` : ''
      return {
        source: 'file' as const,
        author: trigger.actor.login,
        url: pathToFileURL(img.path as string).href,
        title: `pasted image ${i + 1}`,
        text: `Pasted image: ${img.path} (${mimeType}${bytes}). Read it directly with your file tools.`,
      }
    })
  return [
    ...rawFiles.map((f) => ({
      source: 'file' as const,
      author: trigger.actor.login,
      url: f.resolvedPath && !f.error && !f.missing ? pathToFileURL(f.resolvedPath).href : f.path,
      title: f.path,
      text: formatAttachedFileContext(f),
    })),
    ...images,
  ]
}
