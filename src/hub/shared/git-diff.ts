// Read-only git status and single-file diff helpers for Hub workspace routes.
import { execFile } from 'node:child_process'
import { existsSync, realpathSync, statSync } from 'node:fs'
import { lstat, open, realpath, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { dirname, join, relative, resolve, sep } from 'node:path'
import type { ProjectConfig } from '../../config/defaults.ts'
import {
  cleanGitDiffTargets,
  diffTargetDedupeKey,
  isValidGitRefName,
  type GitCompareMode,
  type GitDiffScope,
  type GitDiffTarget,
} from '../../protocol/git-diff.ts'
import {
  findOwningProject,
  realpathLoose,
  resolveProjectRoots,
  resolveTarget,
  selectGuardBase,
  type FsBrowseError,
  type ProjectRoot,
} from './fs-browse.ts'
import { isPathInside, isSensitiveFilePath } from './path-guard.ts'

export type { GitCompareMode, GitDiffScope }
export type GitFileStatus = 'M' | 'A' | 'D' | '?' | 'R'

export interface GitChangedFile {
  path: string
  absolutePath: string
  status: GitFileStatus
  added: number
  removed: number
  binary: boolean
  oldPath?: string
  staged?: boolean
  unstaged?: boolean
}

export interface GitStatusResult {
  isGitRepo: boolean
  repoRoot: string
  branch: string | null
  checkedOutBranch: string | null
  baseRef: string | null
  sourceRef: string | null
  targetRef: string | null
  mergeBase: string | null
  compareMode: GitCompareMode | null
  workingTreeDirty?: boolean
  uncommittedCount?: number
  scope: GitDiffScope
  files: GitChangedFile[]
  totalAdded: number
  totalRemoved: number
  truncated: boolean
}

export interface GitFileDiffResult {
  repoRoot: string
  filePath: string
  absolutePath: string
  status: GitFileStatus
  scope: GitDiffScope
  baseRef: string | null
  sourceRef: string | null
  targetRef: string | null
  compareMode: GitCompareMode | null
  oldPath?: string
  binary: boolean
  truncated: boolean
  added: number
  removed: number
  diff: string
}

export interface GitRefsResult {
  isGitRepo: boolean
  repoRoot: string
  currentBranch: string | null
  defaultBaseRef: string | null
  localBranches: string[]
  remoteBranches: string[]
  truncated: boolean
}

export const MAX_DIFF_BYTES = 512 * 1024
const GIT_TIMEOUT_MS = 10_000
const GIT_MAX_BUFFER = 4 * 1024 * 1024
const BINARY_PROBE_BYTES = 8192
const UNTRACKED_READ_CHUNK_BYTES = 64 * 1024
const MAX_STATUS_FILES = 500
const STATUS_CONCURRENCY = 16
const DEFAULT_REFS_LIMIT = 200
const MAX_REFS_LIMIT = 500

export const CUSTOM_PATH_FORBIDDEN = 'admin permission required to inspect custom paths'
export const SENSITIVE_FILE_BLOCKED = 'access to sensitive or credential files is blocked'

function errorCode(e: unknown): string | undefined {
  return (e as { code?: string } | null)?.code
}

export function toPosixPath(p: string): string {
  return sep === '/' ? p : p.split(sep).join('/')
}

export function isValidGitRef(ref: string): boolean {
  return isValidGitRefName(ref)
}

/** Walks up parent directories checking for `.git` (works for both repos and worktrees). */
export function findGitRepoRootSync(dir: string): string | null {
  let cur = resolve(dir)
  for (;;) {
    if (existsSync(join(cur, '.git'))) return cur
    const parent = dirname(cur)
    if (parent === cur) return null
    cur = parent
  }
}

export function isGitRepoDirSync(dir: string): boolean {
  return findGitRepoRootSync(dir) !== null
}

/**
 * Cleans and verifies candidate GitDiffTarget entries synchronously:
 * expands `~`, verifies each repoPath is an existing directory inside a Git repo,
 * normalizes `repoPath` to its real repo root, and deduplicates.
 */
export function verifyGitDiffTargetsSync(rawTargets: unknown): {
  verified: GitDiffTarget[]
  errors: string[]
} {
  if (!Array.isArray(rawTargets) || rawTargets.length === 0) {
    return { verified: [], errors: [] }
  }
  const cleaned = cleanGitDiffTargets(rawTargets)
  const errors: string[] = []
  if (cleaned.length === 0) {
    return {
      verified: [],
      errors: ['no valid diff targets (check repoPath, scope, sourceRef, and targetRef)'],
    }
  }
  const home = homedir()
  const verified: GitDiffTarget[] = []
  const seen = new Set<string>()
  for (const t of cleaned) {
    const resolved = resolveTarget(t.repoPath, home)
    if (!resolved) {
      errors.push(`invalid repoPath: ${t.repoPath}`)
      continue
    }
    let realDir: string
    try {
      const st = statSync(resolved)
      if (!st.isDirectory()) {
        errors.push(`repoPath is not a directory: ${t.repoPath}`)
        continue
      }
      realDir = realpathSync(resolved)
    } catch {
      errors.push(`repoPath not found: ${t.repoPath}`)
      continue
    }
    const repoRoot = findGitRepoRootSync(realDir)
    if (!repoRoot) {
      errors.push(`repoPath is not a git repository: ${t.repoPath}`)
      continue
    }
    let realRoot = repoRoot
    try {
      realRoot = realpathSync(repoRoot)
    } catch {
      // Keep repoRoot if realpath fails unexpectedly.
    }
    const normalized: GitDiffTarget = { ...t, repoPath: realRoot }
    const dedupe = diffTargetDedupeKey(normalized)
    if (seen.has(dedupe)) continue
    seen.add(dedupe)
    verified.push(normalized)
  }
  return { verified, errors }
}

export function buildReadOnlyGitArgs(args: string[]): string[] {
  return ['--no-optional-locks', ...args]
}

function runGit(
  cwd: string,
  args: string[],
  timeoutMs = GIT_TIMEOUT_MS,
  maxBuffer = GIT_MAX_BUFFER,
): Promise<{
  stdout: Buffer
  stderr: string
  exitCode: number
  timedOut: boolean
  maxBufferExceeded: boolean
}> {
  return new Promise((resolvePromise) => {
    execFile(
      'git',
      buildReadOnlyGitArgs(args),
      {
        cwd,
        timeout: timeoutMs,
        maxBuffer,
        encoding: 'buffer',
        env: { ...process.env, GIT_TERMINAL_PROMPT: '0', LC_ALL: 'C' },
      },
      (err, stdout, stderr) => {
        const outBuf = Buffer.isBuffer(stdout) ? stdout : Buffer.from(stdout ?? '')
        const errStr = Buffer.isBuffer(stderr) ? stderr.toString('utf8') : String(stderr ?? '')
        if (!err) {
          resolvePromise({
            stdout: outBuf,
            stderr: errStr,
            exitCode: 0,
            timedOut: false,
            maxBufferExceeded: false,
          })
          return
        }
        const maxBufferExceeded = err.code === 'ERR_CHILD_PROCESS_STDIO_MAXBUFFER'
        const killed = (err as { killed?: boolean }).killed === true
        const signal = (err as { signal?: string }).signal
        const code = typeof err.code === 'number' ? err.code : 1
        resolvePromise({
          stdout: outBuf,
          stderr: errStr || err.message,
          exitCode: code,
          timedOut: !maxBufferExceeded && (killed || signal === 'SIGTERM'),
          maxBufferExceeded,
        })
      },
    )
  })
}

async function resolveExtraAllowedRoots(
  extraRoots: readonly string[] | undefined,
  home: string,
): Promise<ProjectRoot[]> {
  if (!extraRoots?.length) return []
  const resolved = await Promise.all(
    extraRoots.map(async (raw, idx) => {
      const target = resolveTarget(raw, home)
      if (!target) return null
      try {
        return { project: `__diff_target_${idx}`, dir: await realpath(target), rawDir: target }
      } catch {
        return null
      }
    }),
  )
  return resolved.filter((r): r is ProjectRoot => r !== null)
}

export async function resolveDirectoryAccess(input: {
  path?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  extraAllowedRoots?: string[]
}): Promise<{ realDir: string; owning?: ProjectRoot } | FsBrowseError> {
  const allowHostPaths = input.allowHostPaths ?? true
  const home = homedir()
  const raw = input.path?.trim() ?? ''

  // Permission gate runs BEFORE touching the filesystem so non-admins cannot
  // probe host path existence through error shapes.
  let owning: ProjectRoot | undefined
  const target = resolveTarget(raw || undefined, home)
  if (!target) {
    return { status: 400, error: 'unsupported tilde path; use ~ or ~/...' }
  }
  if (!allowHostPaths) {
    if (!raw) {
      return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
    const [projectRoots, extraRoots] = await Promise.all([
      resolveProjectRoots(input.projects ?? [], home),
      resolveExtraAllowedRoots(input.extraAllowedRoots, home),
    ])
    const realProbe = await realpathLoose(target)
    owning = findOwningProject(realProbe, [...projectRoots, ...extraRoots])
    if (!owning) {
      return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
  }

  let realDir: string
  try {
    const st = await stat(target)
    if (!st.isDirectory()) {
      return { status: 400, error: 'path is not a directory' }
    }
    realDir = await realpath(target)
  } catch (e) {
    const code = errorCode(e)
    if (code === 'EACCES' || code === 'EPERM') {
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    }
    if (code === 'ENOENT' || code === 'ENOTDIR') {
      return { status: 400, error: 'directory not found' }
    }
    return { status: 400, error: 'unable to inspect directory' }
  }

  if (!allowHostPaths && (!owning || !isPathInside(realDir, owning.dir))) {
    return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
  }

  return { realDir, owning }
}

export async function detectRepoRoot(dir: string): Promise<string | null> {
  const res = await runGit(dir, ['rev-parse', '--show-toplevel'])
  if (res.exitCode !== 0) return null
  const top = res.stdout.toString('utf8').trim()
  if (!top) return null
  try {
    return await realpath(top)
  } catch {
    return top
  }
}

export async function detectBranch(repoRoot: string): Promise<string | null> {
  const symbolic = await runGit(repoRoot, ['symbolic-ref', '--short', 'HEAD'])
  if (symbolic.exitCode === 0) {
    const name = symbolic.stdout.toString('utf8').trim()
    if (name) return name
  }
  const detached = await runGit(repoRoot, ['rev-parse', '--short', 'HEAD'])
  if (detached.exitCode === 0) {
    const sha = detached.stdout.toString('utf8').trim()
    if (sha) return `HEAD (${sha})`
  }
  return null
}

async function hasHeadCommit(repoRoot: string): Promise<boolean> {
  const res = await runGit(repoRoot, ['rev-parse', '--verify', 'HEAD'])
  return res.exitCode === 0
}

async function resolveBaseRef(
  repoRoot: string,
  requestedBaseRef?: string,
): Promise<{ ref: string; mergeBase: string } | null> {
  const candidates: string[] = []
  if (requestedBaseRef?.trim()) {
    const trimmed = requestedBaseRef.trim()
    if (!isValidGitRef(trimmed)) return null
    candidates.push(trimmed)
  } else {
    const originHead = await runGit(repoRoot, [
      'symbolic-ref',
      '--short',
      'refs/remotes/origin/HEAD',
    ])
    if (originHead.exitCode === 0) {
      const name = originHead.stdout.toString('utf8').trim()
      if (name && isValidGitRef(name)) candidates.push(name)
    }
    candidates.push('origin/main', 'origin/master', 'main', 'master', 'HEAD~1')
  }

  const uniqueCandidates: string[] = []
  const seen = new Set<string>()
  for (const ref of candidates) {
    if (seen.has(ref)) continue
    seen.add(ref)
    uniqueCandidates.push(ref)
  }

  const verifiedRefs = await Promise.all(
    uniqueCandidates.map(async (ref) => {
      const verify = await runGit(repoRoot, ['rev-parse', '--verify', `${ref}^{commit}`])
      return verify.exitCode === 0 ? ref : null
    }),
  )

  for (const ref of verifiedRefs) {
    if (!ref) continue
    const mb = await runGit(repoRoot, ['merge-base', 'HEAD', ref])
    if (mb.exitCode === 0) {
      const sha = mb.stdout.toString('utf8').trim()
      if (sha) return { ref, mergeBase: sha }
    }
  }
  return null
}

function parseNumstatZ(
  buf: Buffer,
): Map<string, { added: number; removed: number; binary: boolean }> {
  const stats = new Map<string, { added: number; removed: number; binary: boolean }>()
  const text = buf.toString('utf8')
  const parts = text.split('\0')
  let i = 0
  while (i < parts.length) {
    const token = parts[i]
    i++
    if (!token) continue
    const tab1 = token.indexOf('\t')
    if (tab1 < 0) continue
    const tab2 = token.indexOf('\t', tab1 + 1)
    if (tab2 < 0) continue
    const rawAdded = token.slice(0, tab1)
    const rawRemoved = token.slice(tab1 + 1, tab2)
    let filePath = token.slice(tab2 + 1)
    // For renames with -z, path field is empty and followed by oldPath\0newPath\0.
    if (filePath === '') {
      // Skip oldPath, take newPath
      i++
      filePath = parts[i] ?? ''
      i++
    }
    if (!filePath) continue
    const binary = rawAdded === '-' || rawRemoved === '-'
    const added = binary ? 0 : Math.max(0, Number.parseInt(rawAdded, 10) || 0)
    const removed = binary ? 0 : Math.max(0, Number.parseInt(rawRemoved, 10) || 0)
    stats.set(filePath, { added, removed, binary })
  }
  return stats
}

async function inspectUntrackedFile(
  absPath: string,
  chunkBuf: Buffer,
): Promise<{ added: number; binary: boolean }> {
  let handle
  try {
    const st = await lstat(absPath)
    if (!st.isFile()) return { added: 0, binary: false }
    handle = await open(absPath, 'r')
  } catch {
    return { added: 0, binary: false }
  }
  try {
    let totalRead = 0
    let lines = 0
    let lastByte = 0
    while (totalRead < MAX_DIFF_BYTES) {
      const toRead = Math.min(chunkBuf.length, MAX_DIFF_BYTES - totalRead)
      const { bytesRead } = await handle.read(chunkBuf, 0, toRead, totalRead)
      if (bytesRead === 0) break
      if (totalRead < BINARY_PROBE_BYTES) {
        const probeEnd = Math.min(bytesRead, BINARY_PROBE_BYTES - totalRead)
        for (let i = 0; i < probeEnd; i++) {
          if (chunkBuf[i] === 0) return { added: 0, binary: true }
        }
      }
      for (let i = 0; i < bytesRead; i++) {
        if (chunkBuf[i] === 0x0a) lines++
      }
      lastByte = chunkBuf[bytesRead - 1]
      totalRead += bytesRead
    }
    if (totalRead === 0) return { added: 0, binary: false }
    if (lastByte !== 0x0a) lines++
    return { added: lines, binary: false }
  } catch {
    return { added: 0, binary: false }
  } finally {
    await handle.close()
  }
}

function mapPorcelainStatus(xy: string): GitFileStatus {
  if (xy === '??') return '?'
  if (xy.includes('R')) return 'R'
  if (xy.includes('A')) return 'A'
  if (xy.includes('D')) return 'D'
  return 'M'
}

function mapNameStatusCode(code: string): GitFileStatus {
  const c = code.charAt(0)
  if (c === 'A') return 'A'
  if (c === 'D') return 'D'
  if (c === 'R') return 'R'
  return 'M'
}

function countPorcelainZEntries(buf: Buffer): number {
  const tokens = buf.toString('utf8').split('\0')
  let count = 0
  let i = 0
  while (i < tokens.length) {
    const entry = tokens[i]
    i++
    if (!entry || entry.length < 4) continue
    const xy = entry.slice(0, 2)
    if (xy.includes('R') || xy.includes('C')) {
      i++
    }
    count++
  }
  return count
}

export async function isAllowedRepoFile(
  absPath: string,
  allowHostPaths: boolean,
  owning?: ProjectRoot,
): Promise<boolean> {
  if (allowHostPaths) return true
  if (!owning) return false
  if (!isPathInside(absPath, owning.dir)) return false
  const base = selectGuardBase(absPath, owning.dir, owning.rawDir)
  if (isSensitiveFilePath(absPath, base)) return false
  const real = await realpathLoose(absPath)
  if (!isPathInside(real, owning.dir)) return false
  if (isSensitiveFilePath(real, owning.dir)) return false
  return true
}

function truncateUtf8Buffer(buf: Buffer, maxBytes: number): { text: string; truncated: boolean } {
  if (buf.length <= maxBytes) {
    return { text: buf.toString('utf8'), truncated: false }
  }
  // Step back past any incomplete UTF-8 continuation bytes (0b10xxxxxx).
  let end = maxBytes
  while (end > 0 && (buf[end] & 0xc0) === 0x80) {
    end--
  }
  const sliced = buf.subarray(0, end).toString('utf8')
  const lastNewline = sliced.lastIndexOf('\n')
  const clean = lastNewline > 0 ? sliced.slice(0, lastNewline + 1) : sliced
  return { text: clean, truncated: true }
}

function countDiffLines(diffText: string): { added: number; removed: number } {
  let added = 0
  let removed = 0
  for (const line of diffText.split('\n')) {
    if (line.startsWith('+++') || line.startsWith('---')) continue
    if (line.startsWith('+')) added++
    else if (line.startsWith('-')) removed++
  }
  return { added, removed }
}

function looksLikeBinaryDiff(diffText: string): boolean {
  for (const line of diffText.split('\n')) {
    if (line.startsWith('Binary files ') && line.endsWith(' differ')) return true
    if (line === 'GIT binary patch') return true
    if (line.startsWith('@@ ')) return false
  }
  return false
}

async function detectDefaultBaseRefName(repoRoot: string): Promise<string | null> {
  const candidates: string[] = []
  const originHead = await runGit(repoRoot, ['symbolic-ref', '--short', 'refs/remotes/origin/HEAD'])
  if (originHead.exitCode === 0) {
    const name = originHead.stdout.toString('utf8').trim()
    if (name && isValidGitRef(name)) candidates.push(name)
  }
  candidates.push('origin/main', 'origin/master', 'main', 'master')
  const seen = new Set<string>()
  for (const ref of candidates) {
    if (seen.has(ref)) continue
    seen.add(ref)
    const verify = await runGit(repoRoot, ['rev-parse', '--verify', `${ref}^{commit}`])
    if (verify.exitCode === 0) return ref
  }
  return null
}

async function resolveCompareRefs(
  repoRoot: string,
  input: { sourceRef?: string; targetRef?: string; baseRef?: string; compareMode?: string },
): Promise<
  | {
      sourceRef: string
      targetRef: string
      compareMode: GitCompareMode
      mergeBase: string | null
      fromRef: string
    }
  | FsBrowseError
> {
  const sourceRef = input.sourceRef?.trim() || 'HEAD'
  if (sourceRef !== 'HEAD' && !isValidGitRef(sourceRef)) {
    return { status: 400, error: 'invalid sourceRef' }
  }
  const requestedTarget = input.targetRef?.trim() || input.baseRef?.trim() || ''
  if (requestedTarget && !isValidGitRef(requestedTarget)) {
    return { status: 400, error: 'invalid targetRef' }
  }
  const compareMode: GitCompareMode = input.compareMode === 'two-dot' ? 'two-dot' : 'three-dot'

  const verifySource = await runGit(repoRoot, ['rev-parse', '--verify', `${sourceRef}^{commit}`])
  if (verifySource.exitCode !== 0) {
    return { status: 400, error: `sourceRef not found: ${sourceRef}` }
  }

  let targetRef = requestedTarget
  if (targetRef) {
    const verifyTarget = await runGit(repoRoot, ['rev-parse', '--verify', `${targetRef}^{commit}`])
    if (verifyTarget.exitCode !== 0) {
      return { status: 400, error: `targetRef not found: ${targetRef}` }
    }
  } else {
    const detected = await detectDefaultBaseRefName(repoRoot)
    if (!detected) {
      return {
        status: 400,
        error: 'unable to auto-detect targetRef; specify targetRef explicitly',
      }
    }
    targetRef = detected
  }

  if (compareMode === 'two-dot') {
    return { sourceRef, targetRef, compareMode, mergeBase: null, fromRef: targetRef }
  }

  const mb = await runGit(repoRoot, ['merge-base', targetRef, sourceRef])
  const mergeBase = mb.exitCode === 0 ? mb.stdout.toString('utf8').trim() : ''
  if (!mergeBase) {
    return {
      status: 400,
      error: `no common ancestor between ${targetRef} and ${sourceRef}; switch to two-dot compareMode`,
    }
  }
  return { sourceRef, targetRef, compareMode, mergeBase, fromRef: mergeBase }
}

function parseDiffScope(raw?: string): GitDiffScope {
  if (raw === 'base') return 'base'
  if (raw === 'compare') return 'compare'
  return 'working'
}

async function collectDiffStatusFiles(
  repoRoot: string,
  nameStatusStdout: Buffer,
  numstatStdout: Buffer,
  allowHostPaths: boolean,
  owning?: ProjectRoot,
): Promise<{
  files: GitChangedFile[]
  totalAdded: number
  totalRemoved: number
  truncated: boolean
}> {
  const statsMap = parseNumstatZ(numstatStdout)
  const tokens = nameStatusStdout.toString('utf8').split('\0')
  const candidates: {
    status: GitFileStatus
    filePath: string
    absPath: string
    oldPath?: string
    absOldPath?: string
  }[] = []
  let i = 0
  while (i < tokens.length) {
    const code = tokens[i]
    i++
    if (!code) continue
    const status = mapNameStatusCode(code)
    let oldPath: string | undefined
    let filePath: string
    if (status === 'R') {
      oldPath = tokens[i] ?? ''
      i++
      filePath = tokens[i] ?? ''
      i++
    } else {
      filePath = tokens[i] ?? ''
      i++
    }
    if (!filePath) continue
    const absPath = resolve(repoRoot, filePath)
    if (!isPathInside(absPath, repoRoot)) continue
    let absOldPath: string | undefined
    if (oldPath) {
      absOldPath = resolve(repoRoot, oldPath)
      if (!isPathInside(absOldPath, repoRoot)) continue
    }
    candidates.push({ status, filePath, absPath, oldPath, absOldPath })
  }

  const rawFiles: GitChangedFile[] = []
  const maxCollect = MAX_STATUS_FILES + 1
  for (
    let offset = 0;
    offset < candidates.length && rawFiles.length < maxCollect;
    offset += STATUS_CONCURRENCY
  ) {
    const batch = candidates.slice(offset, offset + STATUS_CONCURRENCY)
    const allowedFlags = await Promise.all(
      batch.map(async (c) => {
        if (!(await isAllowedRepoFile(c.absPath, allowHostPaths, owning))) return false
        if (c.absOldPath && !(await isAllowedRepoFile(c.absOldPath, allowHostPaths, owning))) {
          return false
        }
        return true
      }),
    )
    for (let j = 0; j < batch.length; j++) {
      if (!allowedFlags[j]) continue
      const c = batch[j]
      const st = statsMap.get(c.filePath)
      rawFiles.push({
        path: toPosixPath(c.filePath),
        absolutePath: c.absPath,
        status: c.status,
        added: st?.added ?? 0,
        removed: st?.removed ?? 0,
        binary: st?.binary ?? false,
        ...(c.oldPath ? { oldPath: toPosixPath(c.oldPath) } : {}),
      })
      if (rawFiles.length >= maxCollect) break
    }
  }

  const truncated = rawFiles.length > MAX_STATUS_FILES
  const files = rawFiles.slice(0, MAX_STATUS_FILES)
  let totalAdded = 0
  let totalRemoved = 0
  for (const f of files) {
    totalAdded += f.added
    totalRemoved += f.removed
  }
  return { files, totalAdded, totalRemoved, truncated }
}

export async function listGitRefs(input: {
  path?: string
  query?: string
  limit?: number
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  extraAllowedRoots?: string[]
}): Promise<GitRefsResult | FsBrowseError> {
  const accessRes = await resolveDirectoryAccess(input)
  if ('error' in accessRes) return accessRes
  const { realDir } = accessRes
  const repoRoot = await detectRepoRoot(realDir)
  if (!repoRoot) {
    return {
      isGitRepo: false,
      repoRoot: realDir,
      currentBranch: null,
      defaultBaseRef: null,
      localBranches: [],
      remoteBranches: [],
      truncated: false,
    }
  }
  const limit = Math.min(MAX_REFS_LIMIT, Math.max(1, Math.floor(input.limit ?? DEFAULT_REFS_LIMIT)))
  const queryLower = (input.query ?? '').trim().toLowerCase()
  const [currentBranch, defaultBaseRef, refsRes] = await Promise.all([
    detectBranch(repoRoot),
    detectDefaultBaseRefName(repoRoot),
    runGit(repoRoot, [
      'for-each-ref',
      '--sort=-committerdate',
      '--format=%(refname:short)%00%(refname)',
      'refs/heads',
      'refs/remotes',
    ]),
  ])
  if (refsRes.timedOut) return { status: 504, error: 'git for-each-ref timed out' }
  if (refsRes.exitCode !== 0) {
    return { status: 400, error: refsRes.stderr.trim() || 'failed to list git refs' }
  }
  const localBranches: string[] = []
  const remoteBranches: string[] = []
  let total = 0
  let truncated = false
  const lines = refsRes.stdout.toString('utf8').split('\n')
  for (const line of lines) {
    if (!line) continue
    const nul = line.indexOf('\0')
    if (nul < 0) continue
    const shortName = line.slice(0, nul).trim()
    const fullName = line.slice(nul + 1).trim()
    if (!shortName) continue
    if (fullName.startsWith('refs/remotes/') && shortName.endsWith('/HEAD')) continue
    if (queryLower && !shortName.toLowerCase().includes(queryLower)) continue
    if (total >= limit) {
      truncated = true
      break
    }
    if (fullName.startsWith('refs/heads/')) {
      localBranches.push(shortName)
    } else if (fullName.startsWith('refs/remotes/')) {
      remoteBranches.push(shortName)
    }
    total++
  }
  return {
    isGitRepo: true,
    repoRoot,
    currentBranch,
    defaultBaseRef,
    localBranches,
    remoteBranches,
    truncated,
  }
}

export async function getGitStatus(input: {
  path?: string
  scope?: string
  baseRef?: string
  sourceRef?: string
  targetRef?: string
  compareMode?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  extraAllowedRoots?: string[]
  maxBuffer?: number
}): Promise<GitStatusResult | FsBrowseError> {
  const scope = parseDiffScope(input.scope)
  const maxBuffer = input.maxBuffer ?? GIT_MAX_BUFFER
  if (input.baseRef !== undefined && input.baseRef.trim() && !isValidGitRef(input.baseRef)) {
    return { status: 400, error: 'invalid baseRef' }
  }
  if (input.targetRef !== undefined && input.targetRef.trim() && !isValidGitRef(input.targetRef)) {
    return { status: 400, error: 'invalid targetRef' }
  }
  if (
    input.sourceRef !== undefined &&
    input.sourceRef.trim() &&
    input.sourceRef.trim() !== 'HEAD' &&
    !isValidGitRef(input.sourceRef)
  ) {
    return { status: 400, error: 'invalid sourceRef' }
  }

  const accessRes = await resolveDirectoryAccess(input)
  if ('error' in accessRes) return accessRes
  const { realDir, owning } = accessRes
  const allowHostPaths = input.allowHostPaths ?? true

  const repoRoot = await detectRepoRoot(realDir)
  if (!repoRoot) {
    return {
      isGitRepo: false,
      repoRoot: realDir,
      branch: null,
      checkedOutBranch: null,
      baseRef: null,
      sourceRef: null,
      targetRef: null,
      mergeBase: null,
      compareMode: null,
      scope,
      files: [],
      totalAdded: 0,
      totalRemoved: 0,
      truncated: false,
    }
  }

  const [branch, headExists] = await Promise.all([detectBranch(repoRoot), hasHeadCommit(repoRoot)])

  if (scope === 'compare') {
    const compare = await resolveCompareRefs(repoRoot, input)
    if ('error' in compare) return compare
    const diffRange = [compare.fromRef, compare.sourceRef]
    const [nameStatusRes, numstatRes, dirtyRes] = await Promise.all([
      runGit(
        repoRoot,
        ['diff', '-M', '--name-status', '-z', ...diffRange],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
      runGit(repoRoot, ['diff', '-M', '--numstat', '-z', ...diffRange], GIT_TIMEOUT_MS, maxBuffer),
      runGit(repoRoot, ['status', '--porcelain=v1', '-uall', '-z'], GIT_TIMEOUT_MS, maxBuffer),
    ])
    if (nameStatusRes.timedOut || numstatRes.timedOut) {
      return { status: 504, error: 'git diff timed out' }
    }
    if (nameStatusRes.maxBufferExceeded || numstatRes.maxBufferExceeded) {
      return { status: 413, error: 'too many changes to list' }
    }
    if (nameStatusRes.exitCode !== 0) {
      return { status: 400, error: nameStatusRes.stderr.trim() || 'git diff failed' }
    }
    const { files, totalAdded, totalRemoved, truncated } = await collectDiffStatusFiles(
      repoRoot,
      nameStatusRes.stdout,
      numstatRes.stdout,
      allowHostPaths,
      owning,
    )
    const uncommittedCount = dirtyRes.exitCode === 0 ? countPorcelainZEntries(dirtyRes.stdout) : 0
    return {
      isGitRepo: true,
      repoRoot,
      branch,
      checkedOutBranch: branch,
      baseRef: compare.targetRef,
      sourceRef: compare.sourceRef,
      targetRef: compare.targetRef,
      mergeBase: compare.mergeBase,
      compareMode: compare.compareMode,
      workingTreeDirty: uncommittedCount > 0,
      uncommittedCount,
      scope,
      files,
      totalAdded,
      totalRemoved,
      truncated,
    }
  }

  if (scope === 'base') {
    if (!headExists) {
      return {
        isGitRepo: true,
        repoRoot,
        branch,
        checkedOutBranch: branch,
        baseRef: null,
        sourceRef: 'HEAD',
        targetRef: null,
        mergeBase: null,
        compareMode: 'three-dot',
        scope,
        files: [],
        totalAdded: 0,
        totalRemoved: 0,
        truncated: false,
      }
    }
    const baseInfo = await resolveBaseRef(repoRoot, input.baseRef ?? input.targetRef)
    if (!baseInfo) {
      return {
        isGitRepo: true,
        repoRoot,
        branch,
        checkedOutBranch: branch,
        baseRef: null,
        sourceRef: 'HEAD',
        targetRef: null,
        mergeBase: null,
        compareMode: 'three-dot',
        scope,
        files: [],
        totalAdded: 0,
        totalRemoved: 0,
        truncated: false,
      }
    }

    const [nameStatusRes, numstatRes, dirtyRes] = await Promise.all([
      runGit(
        repoRoot,
        ['diff', '-M', '--name-status', '-z', baseInfo.mergeBase],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
      runGit(
        repoRoot,
        ['diff', '-M', '--numstat', '-z', baseInfo.mergeBase],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
      runGit(repoRoot, ['status', '--porcelain=v1', '-uall', '-z'], GIT_TIMEOUT_MS, maxBuffer),
    ])
    if (nameStatusRes.timedOut || numstatRes.timedOut) {
      return { status: 504, error: 'git diff timed out' }
    }
    if (nameStatusRes.maxBufferExceeded || numstatRes.maxBufferExceeded) {
      return { status: 413, error: 'too many changes to list' }
    }
    if (nameStatusRes.exitCode !== 0) {
      return { status: 400, error: nameStatusRes.stderr.trim() || 'git diff failed' }
    }
    const { files, totalAdded, totalRemoved, truncated } = await collectDiffStatusFiles(
      repoRoot,
      nameStatusRes.stdout,
      numstatRes.stdout,
      allowHostPaths,
      owning,
    )
    const uncommittedCount = dirtyRes.exitCode === 0 ? countPorcelainZEntries(dirtyRes.stdout) : 0
    return {
      isGitRepo: true,
      repoRoot,
      branch,
      checkedOutBranch: branch,
      baseRef: baseInfo.ref,
      sourceRef: 'HEAD',
      targetRef: baseInfo.ref,
      mergeBase: baseInfo.mergeBase,
      compareMode: 'three-dot',
      workingTreeDirty: uncommittedCount > 0,
      uncommittedCount,
      scope,
      files,
      totalAdded,
      totalRemoved,
      truncated,
    }
  }

  // Working tree scope: staged + unstaged + untracked.
  const [porcelainRes, numstatRes] = await Promise.all([
    runGit(repoRoot, ['status', '--porcelain=v1', '-uall', '-z'], GIT_TIMEOUT_MS, maxBuffer),
    headExists
      ? runGit(repoRoot, ['diff', '--numstat', '-z', 'HEAD'], GIT_TIMEOUT_MS, maxBuffer)
      : runGit(repoRoot, ['diff', '--cached', '--numstat', '-z'], GIT_TIMEOUT_MS, maxBuffer),
  ])
  if (porcelainRes.timedOut || numstatRes.timedOut) {
    return { status: 504, error: 'git status timed out' }
  }
  if (porcelainRes.maxBufferExceeded || numstatRes.maxBufferExceeded) {
    return { status: 413, error: 'too many changes to list' }
  }
  if (porcelainRes.exitCode !== 0) {
    return { status: 400, error: porcelainRes.stderr.trim() || 'git status failed' }
  }

  const statsMap = parseNumstatZ(numstatRes.stdout)
  const tokens = porcelainRes.stdout.toString('utf8').split('\0')
  const rawEntries: {
    status: GitFileStatus
    path: string
    oldPath?: string
    staged: boolean
    unstaged: boolean
  }[] = []
  let i = 0
  while (i < tokens.length) {
    const entry = tokens[i]
    i++
    if (!entry || entry.length < 4) continue
    const xy = entry.slice(0, 2)
    const filePath = entry.slice(3)
    const status = mapPorcelainStatus(xy)
    const staged = xy !== '??' && xy[0] !== ' ' && xy[0] !== '?'
    const unstaged = xy === '??' || (xy[1] !== ' ' && xy[1] !== undefined)
    let oldPath: string | undefined
    if (xy.includes('R') || xy.includes('C')) {
      oldPath = tokens[i] || undefined
      i++
    }
    if (!filePath) continue
    rawEntries.push({ status, path: filePath, oldPath, staged, unstaged })
  }

  const files: GitChangedFile[] = []
  let truncated = false
  const workerBuffers: (Buffer | undefined)[] = Array.from({ length: STATUS_CONCURRENCY })
  const getWorkerBuffer = (slot: number): Buffer => {
    let buf = workerBuffers[slot]
    if (!buf) {
      buf = Buffer.alloc(UNTRACKED_READ_CHUNK_BYTES)
      workerBuffers[slot] = buf
    }
    return buf
  }

  for (let offset = 0; offset < rawEntries.length; offset += STATUS_CONCURRENCY) {
    const batch = rawEntries.slice(offset, offset + STATUS_CONCURRENCY)
    if (files.length >= MAX_STATUS_FILES) {
      const allowedFlags = await Promise.all(
        batch.map(async (item) => {
          const absPath = resolve(repoRoot, item.path)
          if (!isPathInside(absPath, repoRoot)) return false
          return isAllowedRepoFile(absPath, allowHostPaths, owning)
        }),
      )
      if (allowedFlags.some(Boolean)) {
        truncated = true
        break
      }
      continue
    }
    const batchResults = await Promise.all(
      batch.map(async (item, slot): Promise<GitChangedFile | null> => {
        const absPath = resolve(repoRoot, item.path)
        if (!isPathInside(absPath, repoRoot)) return null
        if (!(await isAllowedRepoFile(absPath, allowHostPaths, owning))) return null
        if (item.status === '?') {
          const inspected = await inspectUntrackedFile(absPath, getWorkerBuffer(slot))
          return {
            path: toPosixPath(item.path),
            absolutePath: absPath,
            status: '?',
            added: inspected.added,
            removed: 0,
            binary: inspected.binary,
            staged: false,
            unstaged: true,
          }
        }
        const st = statsMap.get(item.path)
        return {
          path: toPosixPath(item.path),
          absolutePath: absPath,
          status: item.status,
          added: st?.added ?? 0,
          removed: st?.removed ?? 0,
          binary: st?.binary ?? false,
          staged: item.staged,
          unstaged: item.unstaged,
          ...(item.oldPath ? { oldPath: toPosixPath(item.oldPath) } : {}),
        }
      }),
    )

    for (let j = 0; j < batchResults.length; j++) {
      const file = batchResults[j]
      if (!file) continue
      if (files.length >= MAX_STATUS_FILES) {
        truncated = true
        break
      }
      files.push(file)
    }
    if (truncated) break
  }

  let totalAdded = 0
  let totalRemoved = 0
  for (const f of files) {
    totalAdded += f.added
    totalRemoved += f.removed
  }

  return {
    isGitRepo: true,
    repoRoot,
    branch,
    checkedOutBranch: branch,
    baseRef: null,
    sourceRef: null,
    targetRef: null,
    mergeBase: null,
    compareMode: null,
    workingTreeDirty: files.length > 0,
    uncommittedCount: files.length,
    scope,
    files,
    totalAdded,
    totalRemoved,
    truncated,
  }
}

async function synthesizeUntrackedDiff(
  absPath: string,
  relPath: string,
): Promise<{ diff: string; added: number; binary: boolean; truncated: boolean } | FsBrowseError> {
  let st
  try {
    st = await stat(absPath)
  } catch (e) {
    const code = errorCode(e)
    if (code === 'ENOENT' || code === 'ENOTDIR') return { status: 400, error: 'file not found' }
    if (code === 'EACCES' || code === 'EPERM') {
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    }
    return { status: 400, error: 'unable to inspect file' }
  }
  if (!st.isFile()) return { status: 400, error: 'path is not a regular file' }

  let handle
  try {
    handle = await open(absPath, 'r')
  } catch (e) {
    const code = errorCode(e)
    if (code === 'EACCES' || code === 'EPERM') {
      return { status: 403, error: 'permission denied', code: 'PERMISSION_DENIED' }
    }
    return { status: 400, error: 'unable to read file' }
  }

  try {
    const buf = Buffer.alloc(MAX_DIFF_BYTES)
    const { bytesRead } = await handle.read(buf, 0, MAX_DIFF_BYTES, 0)
    const probe = Math.min(bytesRead, BINARY_PROBE_BYTES)
    for (let i = 0; i < probe; i++) {
      if (buf[i] === 0) {
        return { diff: '', added: 0, binary: true, truncated: false }
      }
    }
    const contentBuf = buf.subarray(0, bytesRead)
    const rawText = contentBuf.toString('utf8')
    const lines = rawText.length === 0 ? [] : rawText.replace(/\r\n/g, '\n').split('\n')
    if (lines.length > 0 && lines[lines.length - 1] === '') {
      lines.pop()
    }
    const header = `--- /dev/null\n+++ b/${relPath}\n@@ -0,0 +1,${lines.length} @@\n`
    const body = lines.map((l) => `+${l}`).join('\n')
    const full = lines.length > 0 ? `${header}${body}\n` : header
    const fullBuf = Buffer.from(full, 'utf8')
    const capped = truncateUtf8Buffer(fullBuf, MAX_DIFF_BYTES)
    const truncated = st.size > bytesRead || capped.truncated
    return {
      diff: capped.text,
      added: lines.length,
      binary: false,
      truncated,
    }
  } finally {
    await handle.close()
  }
}

export async function getGitFileDiff(input: {
  path?: string
  filePath?: string
  oldPath?: string
  scope?: string
  baseRef?: string
  sourceRef?: string
  targetRef?: string
  compareMode?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  extraAllowedRoots?: string[]
  maxBuffer?: number
}): Promise<GitFileDiffResult | FsBrowseError> {
  const scope = parseDiffScope(input.scope)
  const maxBuffer = input.maxBuffer ?? GIT_MAX_BUFFER
  if (input.baseRef !== undefined && input.baseRef.trim() && !isValidGitRef(input.baseRef)) {
    return { status: 400, error: 'invalid baseRef' }
  }
  if (input.targetRef !== undefined && input.targetRef.trim() && !isValidGitRef(input.targetRef)) {
    return { status: 400, error: 'invalid targetRef' }
  }
  if (
    input.sourceRef !== undefined &&
    input.sourceRef.trim() &&
    input.sourceRef.trim() !== 'HEAD' &&
    !isValidGitRef(input.sourceRef)
  ) {
    return { status: 400, error: 'invalid sourceRef' }
  }
  const rawFile = input.filePath?.trim() ?? ''
  if (!rawFile) {
    return { status: 400, error: 'filePath is required' }
  }

  const accessRes = await resolveDirectoryAccess(input)
  if ('error' in accessRes) return accessRes
  const { realDir, owning } = accessRes
  const allowHostPaths = input.allowHostPaths ?? true

  const repoRoot = await detectRepoRoot(realDir)
  if (!repoRoot) {
    return { status: 400, error: 'path is not a git repository' }
  }

  const validateFileCandidate = async (
    raw: string,
  ): Promise<{ abs: string; rel: string } | FsBrowseError> => {
    const candidateAbs = raw.startsWith('/') ? resolve(raw) : resolve(repoRoot, raw)
    if (!isPathInside(candidateAbs, repoRoot)) {
      return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
    if (!allowHostPaths) {
      if (!owning || !isPathInside(candidateAbs, owning.dir)) {
        return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
      }
      const base = selectGuardBase(candidateAbs, owning.dir, owning.rawDir)
      if (isSensitiveFilePath(candidateAbs, base)) {
        return { status: 403, error: SENSITIVE_FILE_BLOCKED, code: 'SENSITIVE_FILE_BLOCKED' }
      }
      const realFile = await realpathLoose(candidateAbs)
      if (!isPathInside(realFile, owning.dir)) {
        return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
      }
      if (isSensitiveFilePath(realFile, owning.dir)) {
        return { status: 403, error: SENSITIVE_FILE_BLOCKED, code: 'SENSITIVE_FILE_BLOCKED' }
      }
    }
    const relPath = toPosixPath(relative(repoRoot, candidateAbs))
    if (!relPath || relPath.startsWith('..')) {
      return { status: 400, error: 'invalid filePath' }
    }
    return { abs: candidateAbs, rel: relPath }
  }

  const checkedFile = await validateFileCandidate(rawFile)
  if ('error' in checkedFile) return checkedFile
  const { abs: candidateAbs, rel: relPath } = checkedFile

  let oldRelPath: string | undefined
  const rawOld = input.oldPath?.trim()
  if (rawOld) {
    const checkedOld = await validateFileCandidate(rawOld)
    if ('error' in checkedOld) return checkedOld
    oldRelPath = checkedOld.rel
  }

  let fileStatus: GitFileStatus = 'M'
  let resolvedOldPath: string | undefined = oldRelPath
  let resolvedBaseRef: string | null = null
  let resolvedSourceRef: string | null = null
  let resolvedTargetRef: string | null = null
  let resolvedCompareMode: GitCompareMode | null = null
  let diffArgs: string[]
  let nameStatusArgs: string[] | null = null

  if (scope === 'working') {
    const statusRes = await runGit(repoRoot, ['status', '--porcelain=v1', '-z', '--', relPath])
    const statusToken = statusRes.stdout.toString('utf8').split('\0')[0] ?? ''
    fileStatus = statusToken.length >= 2 ? mapPorcelainStatus(statusToken.slice(0, 2)) : 'M'

    if (fileStatus === '?') {
      const synthesized = await synthesizeUntrackedDiff(candidateAbs, relPath)
      if ('error' in synthesized) return synthesized
      return {
        repoRoot,
        filePath: relPath,
        absolutePath: candidateAbs,
        status: '?',
        scope,
        baseRef: null,
        sourceRef: null,
        targetRef: null,
        compareMode: null,
        binary: synthesized.binary,
        truncated: synthesized.truncated,
        added: synthesized.added,
        removed: 0,
        diff: synthesized.diff,
      }
    }
    const headExists = await hasHeadCommit(repoRoot)
    const pathspecs = oldRelPath && oldRelPath !== relPath ? [oldRelPath, relPath] : [relPath]
    diffArgs = headExists
      ? ['diff', '--no-color', '-M', '--unified=3', 'HEAD', '--', ...pathspecs]
      : ['diff', '--cached', '--no-color', '-M', '--unified=3', '--', ...pathspecs]
  } else {
    const pathspecs = oldRelPath && oldRelPath !== relPath ? [oldRelPath, relPath] : [relPath]
    if (scope === 'compare') {
      const compare = await resolveCompareRefs(repoRoot, input)
      if ('error' in compare) return compare
      resolvedBaseRef = compare.targetRef
      resolvedTargetRef = compare.targetRef
      resolvedSourceRef = compare.sourceRef
      resolvedCompareMode = compare.compareMode
      nameStatusArgs = [
        'diff',
        '-M',
        '--name-status',
        '-z',
        compare.fromRef,
        compare.sourceRef,
        '--',
        ...pathspecs,
      ]
      diffArgs = [
        'diff',
        '--no-color',
        '-M',
        '--unified=3',
        compare.fromRef,
        compare.sourceRef,
        '--',
        ...pathspecs,
      ]
    } else {
      const baseInfo = await resolveBaseRef(repoRoot, input.baseRef ?? input.targetRef)
      if (!baseInfo) {
        return {
          repoRoot,
          filePath: relPath,
          absolutePath: candidateAbs,
          status: fileStatus,
          scope,
          baseRef: null,
          sourceRef: 'HEAD',
          targetRef: null,
          compareMode: 'three-dot',
          binary: false,
          truncated: false,
          added: 0,
          removed: 0,
          diff: '',
        }
      }
      resolvedBaseRef = baseInfo.ref
      resolvedTargetRef = baseInfo.ref
      resolvedSourceRef = 'HEAD'
      resolvedCompareMode = 'three-dot'
      nameStatusArgs = ['diff', '-M', '--name-status', '-z', baseInfo.mergeBase, '--', ...pathspecs]
      diffArgs = ['diff', '--no-color', '-M', '--unified=3', baseInfo.mergeBase, '--', ...pathspecs]
    }
  }

  const [diffRes, nsRes] = await Promise.all([
    runGit(repoRoot, diffArgs, GIT_TIMEOUT_MS, maxBuffer),
    nameStatusArgs
      ? runGit(repoRoot, nameStatusArgs, GIT_TIMEOUT_MS, maxBuffer)
      : Promise.resolve(null),
  ])
  if (nsRes && nsRes.exitCode === 0) {
    const nsTokens = nsRes.stdout.toString('utf8').split('\0')
    let idx = 0
    while (idx < nsTokens.length) {
      const code = nsTokens[idx++]
      if (!code) continue
      const mapped = mapNameStatusCode(code)
      if (mapped === 'R') {
        const oldTok = nsTokens[idx++] ?? ''
        const newTok = nsTokens[idx++] ?? ''
        if (newTok === relPath || !resolvedOldPath) {
          fileStatus = 'R'
          if (oldTok) resolvedOldPath = toPosixPath(oldTok)
        }
      } else {
        const pathTok = nsTokens[idx++] ?? ''
        if (pathTok === relPath || nsTokens.filter(Boolean).length === 2) {
          fileStatus = mapped
        }
      }
    }
  }
  if (diffRes.timedOut) {
    return { status: 504, error: 'git diff timed out' }
  }
  if (diffRes.maxBufferExceeded) {
    return { status: 413, error: 'diff output too large to display' }
  }
  if (diffRes.exitCode !== 0) {
    return { status: 400, error: diffRes.stderr.trim() || 'git diff failed' }
  }

  // Quick binary check on the header before capping.
  const headerPreview = diffRes.stdout
    .subarray(0, Math.min(diffRes.stdout.length, 4096))
    .toString('utf8')
  if (looksLikeBinaryDiff(headerPreview)) {
    return {
      repoRoot,
      filePath: relPath,
      absolutePath: candidateAbs,
      status: fileStatus,
      scope,
      baseRef: resolvedBaseRef,
      sourceRef: resolvedSourceRef,
      targetRef: resolvedTargetRef,
      compareMode: resolvedCompareMode,
      ...(resolvedOldPath ? { oldPath: resolvedOldPath } : {}),
      binary: true,
      truncated: false,
      added: 0,
      removed: 0,
      diff: '',
    }
  }

  const capped = truncateUtf8Buffer(diffRes.stdout, MAX_DIFF_BYTES)
  const counts = countDiffLines(capped.text)
  return {
    repoRoot,
    filePath: relPath,
    absolutePath: candidateAbs,
    status: fileStatus,
    scope,
    baseRef: resolvedBaseRef,
    sourceRef: resolvedSourceRef,
    targetRef: resolvedTargetRef,
    compareMode: resolvedCompareMode,
    ...(resolvedOldPath ? { oldPath: resolvedOldPath } : {}),
    binary: false,
    truncated: capped.truncated,
    added: counts.added,
    removed: counts.removed,
    diff: capped.text,
  }
}
