// Directory/file listing, project file search, file preview, and guarded file writing for Hub.
import { randomBytes } from 'node:crypto'
import type { Stats } from 'node:fs'
import {
  access,
  chmod,
  lstat,
  open,
  readdir,
  realpath,
  rename,
  stat,
  unlink,
} from 'node:fs/promises'
import { homedir } from 'node:os'
import { dirname, join, resolve, sep } from 'node:path'
import type { ProjectConfig } from '../../config/defaults.ts'
import { isPathInside, isProtectedMetadataPath, isSensitiveFilePath } from './path-guard.ts'

export type FsBrowseErrorCode =
  | 'SENSITIVE_FILE_BLOCKED'
  | 'CUSTOM_PATH_FORBIDDEN'
  | 'PERMISSION_DENIED'
  | 'FILE_CONFLICT'
  | 'FILE_TOO_LARGE'
  | 'UNFINISHED_TODOS'
  | 'GH_UNAUTHENTICATED'
  | 'GH_INSUFFICIENT_SCOPE'
  | 'THREAD_REPO_MISMATCH'

export interface FsBrowseError {
  status: number
  error: string
  code?: FsBrowseErrorCode
  currentMtimeMs?: number
  currentSizeBytes?: number
}

export interface DirectoryEntry {
  name: string
  path: string
  isGit: boolean
}

export interface DirectoryListing {
  path: string
  home: string
  parent: string | null
  isGit: boolean
  entries: DirectoryEntry[]
  truncated: boolean
}

export interface FsEntry {
  name: string
  path: string
  kind: 'dir' | 'file'
  isGit?: boolean
  sizeBytes?: number
}

export interface FsListing {
  path: string
  home: string
  parent: string | null
  isGit: boolean
  entries: FsEntry[]
  truncated: boolean
}

export interface FileSearchMatch {
  name: string
  relativePath: string
  path: string
  project?: string
  sizeBytes?: number
}

const MAX_ENTRIES = 500
const MAX_SEARCH_VISITED = 3000
const MAX_SEARCH_DEPTH = 6
const DEFAULT_SEARCH_LIMIT = 20
const MAX_SEARCH_LIMIT = 50
const IGNORED_SEARCH_DIRS = new Set([
  '.git',
  'node_modules',
  '.dart_tool',
  'build',
  'dist',
  '.next',
  '.cache',
  'Pods',
  'target',
  '__pycache__',
  '.venv',
  '.idea',
  '.runs',
])

export function resolveTarget(raw: string | undefined, home: string): string | null {
  const trimmed = raw?.trim() ?? ''
  if (!trimmed || trimmed === '~' || trimmed === '~/') return home
  if (trimmed.startsWith('~/')) return join(home, trimmed.slice(2))
  if (trimmed.startsWith('~')) return null
  return resolve(trimmed)
}

async function isGitRepo(dir: string): Promise<boolean> {
  try {
    await access(join(dir, '.git'))
    return true
  } catch {
    return false
  }
}

function errorCode(e: unknown): string | undefined {
  return (e as { code?: string } | null)?.code
}

async function safeFileSize(path: string): Promise<number | undefined> {
  try {
    const st = await stat(path)
    return st.isFile() ? st.size : undefined
  } catch {
    return undefined
  }
}

async function readTargetEntries(input: {
  path?: string
  showHidden?: boolean
  includeFiles: boolean
}): Promise<FsListing | FsBrowseError> {
  const home = homedir()
  const target = resolveTarget(input.path, home)
  if (!target) {
    return { status: 400, error: 'unsupported tilde path; use ~ or ~/...' }
  }
  const showHidden = input.showHidden === true

  try {
    const st = await stat(target)
    if (!st.isDirectory()) {
      return { status: 400, error: 'path is not a directory' }
    }
  } catch (e) {
    const code = errorCode(e)
    if (code === 'EACCES' || code === 'EPERM')
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    if (code === 'ENOENT' || code === 'ENOTDIR')
      return { status: 400, error: 'directory not found' }
    return { status: 400, error: 'unable to inspect directory' }
  }

  let rawEntries
  try {
    rawEntries = await readdir(target, { withFileTypes: true })
  } catch (e) {
    const code = errorCode(e)
    if (code === 'EACCES' || code === 'EPERM')
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    return { status: 400, error: 'unable to read directory' }
  }

  const candidates = rawEntries.filter((entry) => showHidden || !entry.name.startsWith('.'))
  const resolved = await Promise.all(
    candidates.map(
      async (
        entry,
      ): Promise<{
        name: string
        path: string
        kind: 'dir' | 'file'
        sizeBytes?: number
      } | null> => {
        const fullPath = join(target, entry.name)
        if (entry.isDirectory()) return { name: entry.name, path: fullPath, kind: 'dir' }
        if (input.includeFiles && entry.isFile())
          return { name: entry.name, path: fullPath, kind: 'file' }
        if (!entry.isSymbolicLink()) return null
        try {
          const st = await stat(fullPath)
          if (st.isDirectory()) return { name: entry.name, path: fullPath, kind: 'dir' }
          if (input.includeFiles && st.isFile())
            return { name: entry.name, path: fullPath, kind: 'file', sizeBytes: st.size }
          return null
        } catch {
          return null
        }
      },
    ),
  )

  const valid = resolved.filter(
    (e): e is { name: string; path: string; kind: 'dir' | 'file'; sizeBytes?: number } =>
      e !== null,
  )
  valid.sort((a, b) => {
    if (a.kind !== b.kind) return a.kind === 'dir' ? -1 : 1
    return a.name.localeCompare(b.name, undefined, { sensitivity: 'base' })
  })

  const truncated = valid.length > MAX_ENTRIES
  const kept = valid.slice(0, MAX_ENTRIES)
  const [targetIsGit, ...meta] = await Promise.all([
    isGitRepo(target),
    ...kept.map(async (item) => {
      if (item.kind === 'dir') {
        return { isGit: await isGitRepo(item.path) }
      }
      return { sizeBytes: item.sizeBytes ?? (await safeFileSize(item.path)) }
    }),
  ])

  const entries: FsEntry[] = kept.map((item, i) => ({
    name: item.name,
    path: item.path,
    kind: item.kind,
    ...(item.kind === 'dir' ? { isGit: meta[i].isGit ?? false } : {}),
    ...(item.kind === 'file' && meta[i].sizeBytes !== undefined
      ? { sizeBytes: meta[i].sizeBytes }
      : {}),
  }))

  const parentDir = dirname(target)
  return {
    path: target,
    home,
    parent: parentDir !== target ? parentDir : null,
    isGit: targetIsGit,
    entries,
    truncated,
  }
}

export async function listDirectories(input?: {
  path?: string
  showHidden?: boolean
}): Promise<DirectoryListing | FsBrowseError> {
  const out = await readTargetEntries({
    path: input?.path,
    showHidden: input?.showHidden,
    includeFiles: false,
  })
  if ('error' in out) return out
  return {
    path: out.path,
    home: out.home,
    parent: out.parent,
    isGit: out.isGit,
    entries: out.entries.map((e) => ({ name: e.name, path: e.path, isGit: e.isGit === true })),
    truncated: out.truncated,
  }
}

export async function realpathLoose(target: string): Promise<string> {
  try {
    return await realpath(target)
  } catch {
    try {
      const parentReal = await realpath(dirname(target))
      return join(parentReal, target.slice(dirname(target).length + 1))
    } catch {
      return target
    }
  }
}

export interface ProjectRoot {
  project: string
  dir: string
  rawDir: string
}

export async function resolveProjectRoots(
  projects: ProjectConfig[],
  home: string,
): Promise<ProjectRoot[]> {
  const localProjects = projects.filter((p) => p.kind === 'local' && !!p.path)
  const resolved = await Promise.all(
    localProjects.map(async (p) => {
      const target = resolveTarget(p.path, home)
      if (!target) return null
      try {
        return { project: p.name, dir: await realpath(target), rawDir: target }
      } catch {
        return { project: p.name, dir: target, rawDir: target }
      }
    }),
  )
  return resolved.filter((r): r is ProjectRoot => r !== null)
}

export function selectGuardBase(candidate: string, rootDir: string, rawRootDir?: string): string {
  return rawRootDir && !isPathInside(candidate, rootDir) && isPathInside(candidate, rawRootDir)
    ? rawRootDir
    : rootDir
}

async function filterRestrictedEntries(
  entries: FsEntry[],
  rootDir: string,
  rawRootDir?: string,
): Promise<FsEntry[]> {
  const checks = await Promise.all(
    entries.map(async (entry) => {
      const entryBase = selectGuardBase(entry.path, rootDir, rawRootDir)
      const entryCheck = entry.kind === 'dir' ? `${entry.path}/` : entry.path
      if (isSensitiveFilePath(entryCheck, entryBase)) return false
      try {
        const real = await realpath(entry.path)
        const realCheck = entry.kind === 'dir' ? `${real}/` : real
        return isPathInside(real, rootDir) && !isSensitiveFilePath(realCheck, rootDir)
      } catch {
        return false
      }
    }),
  )
  return entries.filter((_, i) => checks[i])
}

export function findOwningProject(
  candidate: string,
  roots: ProjectRoot[],
): ProjectRoot | undefined {
  let best: ProjectRoot | undefined
  for (const r of roots) {
    if (isPathInside(candidate, r.dir) && (!best || r.dir.length > best.dir.length)) {
      best = r
    }
  }
  return best
}

const CUSTOM_BROWSE_FORBIDDEN = 'admin permission required to browse custom paths'
const SENSITIVE_FILE_BLOCKED = 'access to sensitive or credential files is blocked'

export async function listFsEntries(input?: {
  path?: string
  showHidden?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
}): Promise<FsListing | FsBrowseError> {
  const allowHostPaths = input?.allowHostPaths ?? true
  const home = homedir()

  // Permission gate runs BEFORE touching the filesystem so non-admins cannot
  // probe host path existence through error shapes.
  let owning: ProjectRoot | undefined
  if (!allowHostPaths) {
    if (!input?.path?.trim()) {
      return { status: 403, error: CUSTOM_BROWSE_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
    const target = resolveTarget(input.path, home)
    if (!target) return { status: 400, error: 'unsupported tilde path; use ~ or ~/...' }
    const roots = await resolveProjectRoots(input.projects ?? [], home)
    const realTarget = await realpathLoose(target)
    owning = findOwningProject(realTarget, roots)
    if (!owning) {
      return { status: 403, error: CUSTOM_BROWSE_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
  }

  const out = await readTargetEntries({
    path: input?.path,
    showHidden: input?.showHidden,
    includeFiles: true,
  })
  if ('error' in out) return out
  if (allowHostPaths || !owning) return out
  const entries = await filterRestrictedEntries(out.entries, owning.dir, owning.rawDir)
  let parent = out.parent
  if (parent !== null) {
    let realParent: string
    try {
      realParent = await realpath(parent)
    } catch {
      realParent = parent
    }
    if (!isPathInside(realParent, owning.dir)) parent = null
  }
  return { ...out, entries, parent }
}

export interface FsFilePreview {
  path: string
  name: string
  sizeBytes: number
  mtimeMs: number
  kind: 'text' | 'image' | 'binary'
  encoding?: 'utf8' | 'base64'
  mime?: string
  content?: string
  truncated: boolean
}

const DEFAULT_TEXT_MAX_BYTES = 512 * 1024
const MAX_TEXT_BYTES = 512 * 1024
const MAX_IMAGE_BYTES = 5 * 1024 * 1024
const BINARY_PROBE_BYTES = 8192

const IMAGE_MIME_BY_EXT: Record<string, string> = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
}

function resolveRequiredTarget(rawPath: string | undefined, home: string): string | FsBrowseError {
  const raw = rawPath?.trim() ?? ''
  if (!raw) return { status: 400, error: 'path is required' }
  const target = resolveTarget(raw, home)
  if (!target) return { status: 400, error: 'unsupported tilde path; use ~ or ~/...' }
  return target
}

async function inspectCanonicalFile(
  target: string,
): Promise<{ st: Stats; realTarget: string } | FsBrowseError> {
  try {
    const realTarget = await realpath(target)
    const st = await lstat(realTarget)
    return { st, realTarget }
  } catch (e) {
    const code = errorCode(e)
    if (code === 'ENOENT' || code === 'ENOTDIR') return { status: 400, error: 'file not found' }
    if (code === 'EACCES' || code === 'EPERM')
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    return { status: 400, error: 'unable to inspect file' }
  }
}

export async function readFilePreview(input: {
  path?: string
  maxBytes?: number
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
}): Promise<FsFilePreview | FsBrowseError> {
  const home = homedir()
  const target = resolveRequiredTarget(input.path, home)
  if (typeof target !== 'string') return target

  const allowHostPaths = input.allowHostPaths ?? true
  let owning: ProjectRoot | undefined
  if (!allowHostPaths) {
    const roots = await resolveProjectRoots(input.projects ?? [], home)
    const realProbe = await realpathLoose(target)
    owning = findOwningProject(realProbe, roots)
    if (!owning) {
      return {
        status: 403,
        error: 'admin permission required to read custom paths',
        code: 'CUSTOM_PATH_FORBIDDEN',
      }
    }
    const targetBase = selectGuardBase(target, owning.dir, owning.rawDir)
    if (isSensitiveFilePath(target, targetBase) || isSensitiveFilePath(realProbe, owning.dir)) {
      return { status: 403, error: SENSITIVE_FILE_BLOCKED, code: 'SENSITIVE_FILE_BLOCKED' }
    }
  }

  const inspected = await inspectCanonicalFile(target)
  if ('error' in inspected) return inspected
  const { st, realTarget } = inspected

  if (!allowHostPaths) {
    if (!owning || !isPathInside(realTarget, owning.dir)) {
      return {
        status: 403,
        error: 'admin permission required to read custom paths',
        code: 'CUSTOM_PATH_FORBIDDEN',
      }
    }
    if (isSensitiveFilePath(realTarget, owning.dir)) {
      return { status: 403, error: SENSITIVE_FILE_BLOCKED, code: 'SENSITIVE_FILE_BLOCKED' }
    }
  }

  if (!st.isFile()) return { status: 400, error: 'path is not a regular file' }

  const name = realTarget.split(sep).pop() ?? realTarget
  const dot = name.lastIndexOf('.')
  const ext = dot >= 0 ? name.slice(dot).toLowerCase() : ''
  const mime = IMAGE_MIME_BY_EXT[ext]
  const sizeBytes = st.size
  const mtimeMs = Math.round(st.mtimeMs)
  const base = { path: realTarget, name, sizeBytes, mtimeMs }

  if (mime) {
    if (sizeBytes > MAX_IMAGE_BYTES) {
      return { ...base, kind: 'binary', mime, truncated: true }
    }
    try {
      const handle = await open(realTarget, 'r')
      try {
        const buf = await handle.readFile()
        return {
          ...base,
          kind: 'image',
          encoding: 'base64',
          mime,
          content: buf.toString('base64'),
          truncated: false,
        }
      } finally {
        await handle.close()
      }
    } catch (e) {
      const code = errorCode(e)
      if (code === 'EACCES' || code === 'EPERM')
        return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
      return { status: 400, error: 'unable to read file' }
    }
  }

  const limit = Math.min(
    MAX_TEXT_BYTES,
    Math.max(1024, Math.floor(input.maxBytes ?? DEFAULT_TEXT_MAX_BYTES)),
  )
  let handle
  try {
    handle = await open(realTarget, 'r')
  } catch (e) {
    const code = errorCode(e)
    if (code === 'EACCES' || code === 'EPERM')
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    return { status: 400, error: 'unable to read file' }
  }
  try {
    const buf = Buffer.alloc(limit)
    const { bytesRead } = await handle.read(buf, 0, limit, 0)
    const probe = Math.min(bytesRead, BINARY_PROBE_BYTES)
    for (let i = 0; i < probe; i++) {
      if (buf[i] === 0) {
        return { ...base, kind: 'binary', truncated: false }
      }
    }
    const content = buf.subarray(0, bytesRead).toString('utf8')
    return {
      ...base,
      kind: 'text',
      encoding: 'utf8',
      content,
      truncated: sizeBytes > bytesRead,
    }
  } finally {
    await handle.close()
  }
}

export interface FsFileWriteResult {
  path: string
  name: string
  sizeBytes: number
  mtimeMs: number
}

export async function writeFileContent(input: {
  path?: string
  content?: unknown
  expectedMtimeMs?: number
  force?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
}): Promise<FsFileWriteResult | FsBrowseError> {
  const home = homedir()
  const target = resolveRequiredTarget(input.path, home)
  if (typeof target !== 'string') return target

  if (typeof input.content !== 'string') {
    return { status: 400, error: 'content must be a string' }
  }
  const force = input.force === true
  const expectedMtimeMs = input.expectedMtimeMs
  if (!force && (typeof expectedMtimeMs !== 'number' || !Number.isFinite(expectedMtimeMs))) {
    return { status: 400, error: 'expectedMtimeMs is required' }
  }

  const buf = Buffer.from(input.content, 'utf8')
  if (buf.byteLength > MAX_TEXT_BYTES) {
    return {
      status: 413,
      error: `file content exceeds ${MAX_TEXT_BYTES} byte limit`,
      code: 'FILE_TOO_LARGE',
    }
  }

  const allowHostPaths = input.allowHostPaths ?? true
  const roots = await resolveProjectRoots(input.projects ?? [], home)
  const realProbe = await realpathLoose(target)
  const parentReal = await realpathLoose(dirname(target))
  const rawOwning = findOwningProject(target, roots) ?? findOwningProject(parentReal, roots)
  const probeOwning = findOwningProject(realProbe, roots)
  const owning = rawOwning ?? probeOwning

  // Permission gate runs BEFORE touching the filesystem so non-admins cannot
  // probe host path existence through error shapes.
  if (!allowHostPaths && !probeOwning) {
    return {
      status: 403,
      error: 'admin permission required to write custom paths',
      code: 'CUSTOM_PATH_FORBIDDEN',
    }
  }

  // Symlinks resolving outside the owning project root are always forbidden.
  if (rawOwning && !isPathInside(realProbe, rawOwning.dir)) {
    return {
      status: 403,
      error: 'symlink resolves outside owning project root',
      code: 'CUSTOM_PATH_FORBIDDEN',
    }
  }

  // Sensitive files and repository/launch metadata remain non-writable even for admin users.
  const targetBase = owning ? selectGuardBase(target, owning.dir, owning.rawDir) : undefined
  if (
    isSensitiveFilePath(target, targetBase) ||
    isSensitiveFilePath(realProbe, owning?.dir) ||
    isProtectedMetadataPath(target, targetBase) ||
    isProtectedMetadataPath(realProbe, owning?.dir)
  ) {
    return { status: 403, error: SENSITIVE_FILE_BLOCKED, code: 'SENSITIVE_FILE_BLOCKED' }
  }

  const inspected = await inspectCanonicalFile(target)
  if ('error' in inspected) return inspected
  const { st, realTarget } = inspected

  if (rawOwning && !isPathInside(realTarget, rawOwning.dir)) {
    return {
      status: 403,
      error: 'symlink resolves outside owning project root',
      code: 'CUSTOM_PATH_FORBIDDEN',
    }
  }
  if (!allowHostPaths && (!owning || !isPathInside(realTarget, owning.dir))) {
    return {
      status: 403,
      error: 'admin permission required to write custom paths',
      code: 'CUSTOM_PATH_FORBIDDEN',
    }
  }

  const realOwning = findOwningProject(realTarget, roots) ?? owning
  if (
    isSensitiveFilePath(realTarget, realOwning?.dir) ||
    isProtectedMetadataPath(realTarget, realOwning?.dir)
  ) {
    return { status: 403, error: SENSITIVE_FILE_BLOCKED, code: 'SENSITIVE_FILE_BLOCKED' }
  }

  if (!st.isFile()) return { status: 400, error: 'path is not a regular file' }

  const currentMtimeMs = Math.round(st.mtimeMs)
  if (!force && expectedMtimeMs !== undefined && Math.round(expectedMtimeMs) !== currentMtimeMs) {
    return {
      status: 409,
      error: 'file has been modified on disk since last read',
      code: 'FILE_CONFLICT',
      currentMtimeMs,
      currentSizeBytes: st.size,
    }
  }

  const name = realTarget.split(sep).pop() ?? realTarget
  const mode = st.mode & 0o777
  const tempPath = join(
    dirname(realTarget),
    `.${name}.superagent-tmp-${process.pid}-${randomBytes(6).toString('hex')}`,
  )
  let tempCreated = false

  try {
    const handle = await open(tempPath, 'wx', mode)
    tempCreated = true
    try {
      await handle.writeFile(buf)
      await handle.sync()
    } finally {
      await handle.close()
    }
    await chmod(tempPath, mode).catch(() => {})

    // Re-verify canonical target and mtime immediately before atomic rename to tighten TOCTOU window.
    const currentReal = await realpath(target)
    const preRenameSt = await lstat(realTarget)
    if (currentReal !== realTarget || !preRenameSt.isFile()) {
      return { status: 400, error: 'file changed unexpectedly during write' }
    }
    const preRenameMtimeMs = Math.round(preRenameSt.mtimeMs)
    if (
      !force &&
      expectedMtimeMs !== undefined &&
      Math.round(expectedMtimeMs) !== preRenameMtimeMs
    ) {
      return {
        status: 409,
        error: 'file has been modified on disk since last read',
        code: 'FILE_CONFLICT',
        currentMtimeMs: preRenameMtimeMs,
        currentSizeBytes: preRenameSt.size,
      }
    }

    await rename(tempPath, realTarget)
    tempCreated = false
    const nextSt = await lstat(realTarget)
    return {
      path: realTarget,
      name,
      sizeBytes: nextSt.size,
      mtimeMs: Math.round(nextSt.mtimeMs),
    }
  } catch (e) {
    const code = errorCode(e)
    if (code === 'EACCES' || code === 'EPERM' || code === 'EROFS') {
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    }
    return { status: 400, error: 'unable to write file' }
  } finally {
    if (tempCreated) {
      await unlink(tempPath).catch(() => {})
    }
  }
}

export async function searchFiles(input: {
  projects: ProjectConfig[]
  project?: string
  path?: string
  query?: string
  limit?: number
  allowHostPaths: boolean
}): Promise<{ matches: FileSearchMatch[]; truncated: boolean } | FsBrowseError> {
  const home = homedir()
  const limit = Math.min(
    MAX_SEARCH_LIMIT,
    Math.max(1, Math.floor(input.limit ?? DEFAULT_SEARCH_LIMIT)),
  )
  const rawQuery = (input.query ?? '').trim()
  const queryLower = rawQuery.toLowerCase()
  const includeHidden = rawQuery.startsWith('.') || rawQuery.includes('/.')

  const validProjectRoots = await resolveProjectRoots(input.projects, home)

  let roots: { project?: string; dir: string; projectRoot?: string }[] = []
  const rawPath = input.path?.trim()
  if (rawPath) {
    const resolvedPath = resolveTarget(rawPath, home)
    if (!resolvedPath) return { status: 400, error: 'unsupported tilde path; use ~ or ~/...' }
    if (!input.allowHostPaths) {
      const realProbe = await realpathLoose(resolvedPath)
      if (!validProjectRoots.some((r) => isPathInside(realProbe, r.dir))) {
        return {
          status: 403,
          error: 'admin permission required to search custom paths',
          code: 'CUSTOM_PATH_FORBIDDEN',
        }
      }
    }
    let realTarget: string
    try {
      const st = await stat(resolvedPath)
      if (!st.isDirectory()) return { status: 400, error: 'path is not a directory' }
      realTarget = await realpath(resolvedPath)
    } catch (e) {
      const code = errorCode(e)
      if (code === 'EACCES' || code === 'EPERM') {
        if (!input.allowHostPaths)
          return {
            status: 403,
            error: 'admin permission required to search custom paths',
            code: 'CUSTOM_PATH_FORBIDDEN',
          }
        return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
      }
      return { status: 400, error: 'directory not found' }
    }
    const owningProject = findOwningProject(realTarget, validProjectRoots)
    if (!input.allowHostPaths && !owningProject) {
      return {
        status: 403,
        error: 'admin permission required to search custom paths',
        code: 'CUSTOM_PATH_FORBIDDEN',
      }
    }
    roots = [
      {
        dir: realTarget,
        ...(owningProject
          ? { project: owningProject.project, projectRoot: owningProject.dir }
          : {}),
      },
    ]
  } else if (input.project?.trim()) {
    const requested = input.project.trim()
    const matched = validProjectRoots.find((r) => r.project === requested)
    if (!matched) return { status: 404, error: `unknown project ${requested}` }
    roots = [{ ...matched, projectRoot: matched.dir }]
  } else {
    roots = validProjectRoots.map((r) => ({ ...r, projectRoot: r.dir }))
  }

  if (!roots.length) return { matches: [], truncated: false }

  type Candidate = FileSearchMatch & { rank: number }
  const found: Candidate[] = []
  let visited = 0
  let truncated = false

  for (const root of roots) {
    let rootReal: string
    try {
      const st = await stat(root.dir)
      if (!st.isDirectory()) continue
      rootReal = await realpath(root.dir)
    } catch {
      continue
    }

    const queue: { dir: string; relDir: string; depth: number }[] = [
      { dir: rootReal, relDir: '', depth: 0 },
    ]
    const seenDirs = new Set<string>([rootReal])

    while (queue.length > 0 && visited < MAX_SEARCH_VISITED) {
      const cur = queue.shift()!
      let entries
      try {
        entries = await readdir(cur.dir, { withFileTypes: true })
      } catch {
        continue
      }

      for (const entry of entries) {
        if (visited >= MAX_SEARCH_VISITED) {
          truncated = true
          break
        }
        visited++
        if (!includeHidden && entry.name.startsWith('.')) continue
        const fullPath = join(cur.dir, entry.name)
        const relPath = cur.relDir ? `${cur.relDir}/${entry.name}` : entry.name

        let isDir = entry.isDirectory()
        let isFile = entry.isFile()
        let realEntryPath = fullPath
        if (entry.isSymbolicLink()) {
          try {
            realEntryPath = await realpath(fullPath)
            if (realEntryPath !== rootReal && !realEntryPath.startsWith(rootReal + sep)) continue
            const st = await stat(realEntryPath)
            isDir = st.isDirectory()
            isFile = st.isFile()
          } catch {
            continue
          }
        }

        const guardRoot = root.projectRoot ?? rootReal
        const fullCheck = isDir ? `${fullPath}/` : fullPath
        const realCheck = isDir ? `${realEntryPath}/` : realEntryPath
        if (
          !input.allowHostPaths &&
          (isSensitiveFilePath(fullCheck, guardRoot) || isSensitiveFilePath(realCheck, guardRoot))
        ) {
          continue
        }

        if (isDir) {
          if (IGNORED_SEARCH_DIRS.has(entry.name)) continue
          if (cur.depth < MAX_SEARCH_DEPTH && !seenDirs.has(realEntryPath)) {
            seenDirs.add(realEntryPath)
            queue.push({ dir: realEntryPath, relDir: relPath, depth: cur.depth + 1 })
          }
          continue
        }

        if (!isFile) continue
        const nameLower = entry.name.toLowerCase()
        const relLower = relPath.toLowerCase()
        let rank = -1
        if (!queryLower || nameLower.startsWith(queryLower)) rank = 0
        else if (nameLower.includes(queryLower)) rank = 1
        else if (relLower.includes(queryLower)) rank = 2
        if (rank >= 0) {
          found.push({
            name: entry.name,
            relativePath: relPath,
            path: fullPath,
            ...(root.project ? { project: root.project } : {}),
            rank,
          })
        }
      }
      if (visited >= MAX_SEARCH_VISITED) truncated = true
    }
  }

  found.sort((a, b) => {
    if (a.rank !== b.rank) return a.rank - b.rank
    if (a.relativePath.length !== b.relativePath.length)
      return a.relativePath.length - b.relativePath.length
    return a.relativePath.localeCompare(b.relativePath, undefined, { sensitivity: 'base' })
  })

  if (found.length > limit) truncated = true
  const top = found.slice(0, limit)
  const sizes = await Promise.all(top.map((m) => safeFileSize(m.path)))
  return {
    matches: top.map((m, i) => ({
      name: m.name,
      relativePath: m.relativePath,
      path: m.path,
      ...(m.project ? { project: m.project } : {}),
      ...(sizes[i] !== undefined ? { sizeBytes: sizes[i] } : {}),
    })),
    truncated,
  }
}
