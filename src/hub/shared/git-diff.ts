// Read-only git status and single-file diff helpers for Hub workspace routes.
import { execFile } from 'node:child_process'
import { existsSync, realpathSync, statSync } from 'node:fs'
import { access, lstat, open, readFile, realpath, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { basename, dirname, join, relative, resolve, sep } from 'node:path'
import type { ProjectConfig } from '../../config/defaults.ts'
import {
  cleanGitDiffTargets,
  diffTargetDedupeKey,
  isValidGitRefName,
  SAFE_GIT_CONFIG_ARGS,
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
  commitSha?: string | null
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
  commitSha?: string | null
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

export interface GitCommitInfo {
  sha: string
  shortSha: string
  subject: string
  authorName: string
  committedAt: number
  parentCount: number
}

export interface GitCommitsResult {
  isGitRepo: boolean
  repoRoot: string
  baseRef: string | null
  sourceRef: string | null
  commits: GitCommitInfo[]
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
const DEFAULT_COMMITS_LIMIT = 100
const MAX_COMMITS_LIMIT = 200
const EMPTY_TREE_SHA1 = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
const EMPTY_TREE_SHA256 = '6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321'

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

/** Walks up parent directories checking for `.git` asynchronously (works for both repos and worktrees). */
export async function findGitRepoRoot(dir: string): Promise<string | null> {
  let cur = resolve(dir)
  for (;;) {
    try {
      await access(join(cur, '.git'))
      return cur
    } catch {
      // Keep walking up.
    }
    const parent = dirname(cur)
    if (parent === cur) return null
    cur = parent
  }
}

export async function isGitRepoDir(dir: string): Promise<boolean> {
  return (await findGitRepoRoot(dir)) !== null
}

/**
 * Cleans and verifies candidate GitDiffTarget entries asynchronously:
 * expands `~`, verifies each repoPath is an existing directory inside a Git repo,
 * normalizes `repoPath` to its real repo root, and deduplicates.
 */
export async function verifyGitDiffTargets(rawTargets: unknown): Promise<{
  verified: GitDiffTarget[]
  errors: string[]
}> {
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
      const st = await stat(resolved)
      if (!st.isDirectory()) {
        errors.push(`repoPath is not a directory: ${t.repoPath}`)
        continue
      }
      realDir = await realpath(resolved)
    } catch {
      errors.push(`repoPath not found: ${t.repoPath}`)
      continue
    }
    const repoRoot = await findGitRepoRoot(realDir)
    if (!repoRoot) {
      errors.push(`repoPath is not a git repository: ${t.repoPath}`)
      continue
    }
    let realRoot = repoRoot
    try {
      realRoot = await realpath(repoRoot)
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

export { SAFE_GIT_CONFIG_ARGS }

export function buildReadOnlyGitArgs(args: string[]): string[] {
  const effectiveArgs =
    args[0] === 'diff' ? ['diff', '--no-ext-diff', '--no-textconv', ...args.slice(1)] : args
  return ['--no-optional-locks', ...SAFE_GIT_CONFIG_ARGS, ...effectiveArgs]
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

async function isValidGitMarker(gitPath: string): Promise<boolean> {
  try {
    const st = await stat(gitPath)
    if (st.isDirectory()) {
      const headStat = await stat(join(gitPath, 'HEAD'))
      return headStat.isFile()
    }
    if (st.isFile()) {
      const content = await readFile(gitPath, 'utf8')
      return content.trimStart().startsWith('gitdir:')
    }
  } catch {
    return false
  }
  return false
}

export async function detectRepoRoot(dir: string): Promise<string | null> {
  if (process.env.GIT_DIR || process.env.GIT_WORK_TREE || process.env.GIT_CEILING_DIRECTORIES) {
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

  let cur: string
  try {
    cur = await realpath(dir)
    const st = await stat(cur)
    if (!st.isDirectory()) return null
  } catch {
    return null
  }

  for (;;) {
    if (basename(cur) === '.git') return null
    if (await isValidGitMarker(join(cur, '.git'))) return cur
    const parent = dirname(cur)
    if (parent === cur) return null
    cur = parent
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

async function detectDetachedHeadLabel(repoRoot: string): Promise<string | null> {
  const detached = await runGit(repoRoot, ['rev-parse', '--short', 'HEAD'])
  if (detached.exitCode === 0) {
    const sha = detached.stdout.toString('utf8').trim()
    if (sha) return `HEAD (${sha})`
  }
  return null
}

interface ParsedPorcelainV1 {
  branch: string | null
  headExists: boolean
  detached: boolean
  entryTokens: string[]
}

function parsePorcelainV1BranchOutput(buf: Buffer): ParsedPorcelainV1 {
  const tokens = buf.toString('utf8').split('\0')
  let branch: string | null = null
  let headExists = true
  let detached = false
  let startIdx = 0

  const first = tokens[0]
  if (first?.startsWith('## ')) {
    startIdx = 1
    const header = first.slice(3)
    const unbornPrefix = header.startsWith('No commits yet on ')
      ? 'No commits yet on '
      : header.startsWith('Initial commit on ')
        ? 'Initial commit on '
        : null
    if (unbornPrefix) {
      headExists = false
      const name = header.slice(unbornPrefix.length).trim()
      branch = name || null
    } else if (header.startsWith('HEAD (no branch)')) {
      detached = true
      branch = null
    } else {
      const dots = header.indexOf('...')
      const name = (dots >= 0 ? header.slice(0, dots) : header).trim()
      branch = name || null
    }
  }

  return {
    branch,
    headExists,
    detached,
    entryTokens: startIdx > 0 ? tokens.slice(startIdx) : tokens,
  }
}

async function resolveBranchFromPorcelain(
  repoRoot: string,
  statusRes: { exitCode: number; stdout: Buffer },
  parsed: ParsedPorcelainV1,
): Promise<string | null> {
  if (statusRes.exitCode !== 0) return detectBranch(repoRoot)
  if (parsed.detached) return detectDetachedHeadLabel(repoRoot)
  return parsed.branch
}

const DEFAULT_BASE_REF_PATTERNS = [
  'refs/remotes/origin/HEAD',
  'refs/remotes/origin/main',
  'refs/remotes/origin/master',
  'refs/heads/main',
  'refs/heads/master',
] as const

async function detectDefaultBaseRefCandidates(repoRoot: string): Promise<string[]> {
  const res = await runGit(repoRoot, [
    'for-each-ref',
    '--format=%(refname)%09%(symref:short)%09%(objecttype)',
    ...DEFAULT_BASE_REF_PATTERNS,
  ])
  if (res.exitCode !== 0) return []

  const found = new Map<string, { symrefShort: string; objectType: string }>()
  for (const line of res.stdout.toString('utf8').split('\n')) {
    if (!line) continue
    const tab1 = line.indexOf('\t')
    if (tab1 < 0) continue
    const tab2 = line.indexOf('\t', tab1 + 1)
    if (tab2 < 0) continue
    const refname = line.slice(0, tab1)
    const symrefShort = line.slice(tab1 + 1, tab2).trim()
    const objectType = line.slice(tab2 + 1).trim()
    found.set(refname, { symrefShort, objectType })
  }

  const ordered: string[] = []
  const seen = new Set<string>()
  const push = (ref: string) => {
    if (!ref || seen.has(ref)) return
    seen.add(ref)
    ordered.push(ref)
  }

  const originHead = found.get('refs/remotes/origin/HEAD')
  if (
    originHead &&
    originHead.objectType === 'commit' &&
    originHead.symrefShort &&
    isValidGitRef(originHead.symrefShort)
  ) {
    push(originHead.symrefShort)
  }

  const fallbacks: [string, string][] = [
    ['refs/remotes/origin/main', 'origin/main'],
    ['refs/remotes/origin/master', 'origin/master'],
    ['refs/heads/main', 'main'],
    ['refs/heads/master', 'master'],
  ]
  for (const [fullRef, shortRef] of fallbacks) {
    const entry = found.get(fullRef)
    if (entry && entry.objectType === 'commit') {
      push(shortRef)
    }
  }

  return ordered
}

async function resolveBaseRef(
  repoRoot: string,
  requestedBaseRef?: string,
): Promise<{ ref: string; mergeBase: string } | null> {
  if (requestedBaseRef?.trim()) {
    const trimmed = requestedBaseRef.trim()
    if (!isValidGitRef(trimmed)) return null
    const mb = await runGit(repoRoot, ['merge-base', 'HEAD', trimmed])
    if (mb.exitCode === 0) {
      const sha = mb.stdout.toString('utf8').trim()
      if (sha) return { ref: trimmed, mergeBase: sha }
    }
    return null
  }

  const candidates = await detectDefaultBaseRefCandidates(repoRoot)
  for (const ref of candidates) {
    const mb = await runGit(repoRoot, ['merge-base', 'HEAD', ref])
    if (mb.exitCode === 0) {
      const sha = mb.stdout.toString('utf8').trim()
      if (sha) return { ref, mergeBase: sha }
    }
  }

  const fallback = await runGit(repoRoot, ['merge-base', 'HEAD', 'HEAD~1'])
  if (fallback.exitCode === 0) {
    const sha = fallback.stdout.toString('utf8').trim()
    if (sha) return { ref: 'HEAD~1', mergeBase: sha }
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

function countPorcelainZTokens(tokens: readonly string[]): number {
  let count = 0
  let i = 0
  while (i < tokens.length) {
    const entry = tokens[i]
    i++
    if (!entry || entry.length < 4 || entry.startsWith('## ')) continue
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

function unquoteGitPath(raw: string): string {
  if (!raw.startsWith('"') || !raw.endsWith('"') || raw.length < 2) return raw
  const inner = raw.slice(1, -1)
  const bytes: number[] = []
  for (let i = 0; i < inner.length; i++) {
    const ch = inner[i]
    if (ch === '\\' && i + 1 < inner.length) {
      const next = inner[i + 1]
      if (next >= '0' && next <= '7' && i + 3 < inner.length) {
        const oct = inner.slice(i + 1, i + 4)
        if (/^[0-7]{3}$/.test(oct)) {
          bytes.push(Number.parseInt(oct, 8))
          i += 3
          continue
        }
      }
      i++
      switch (next) {
        case 'a':
          bytes.push(0x07)
          break
        case 'b':
          bytes.push(0x08)
          break
        case 'f':
          bytes.push(0x0c)
          break
        case 'n':
          bytes.push(0x0a)
          break
        case 'r':
          bytes.push(0x0d)
          break
        case 't':
          bytes.push(0x09)
          break
        case 'v':
          bytes.push(0x0b)
          break
        case '\\':
          bytes.push(0x5c)
          break
        case '"':
          bytes.push(0x22)
          break
        default:
          bytes.push(...Buffer.from(next, 'utf8'))
      }
    } else {
      bytes.push(...Buffer.from(ch, 'utf8'))
    }
  }
  return Buffer.from(bytes).toString('utf8')
}

function parseUnifiedDiffFileMeta(
  diffText: string,
  relPath: string,
): { status: GitFileStatus; oldPath?: string } | null {
  interface Section {
    status: GitFileStatus
    oldPath?: string
    newPath?: string
    headerTarget?: string
  }
  const sections: Section[] = []
  let current: Section | null = null
  let inHeader = false

  for (const line of diffText.split('\n')) {
    if (line.startsWith('diff --git ')) {
      current = { status: 'M' }
      inHeader = true
      const match = /^diff --git (?:"?a\/.+?"?) (?:"?b\/(.+?)"?)$/.exec(line)
      if (match) {
        current.headerTarget = unquoteGitPath(match[1])
      }
      sections.push(current)
      continue
    }
    if (!current || !inHeader) continue
    if (line.startsWith('@@ ') || line.startsWith('Binary files ') || line === 'GIT binary patch') {
      inHeader = false
      continue
    }
    if (line.startsWith('new file mode ')) {
      current.status = 'A'
    } else if (line.startsWith('deleted file mode ')) {
      current.status = 'D'
    } else if (line.startsWith('rename from ')) {
      current.status = 'R'
      current.oldPath = toPosixPath(unquoteGitPath(line.slice('rename from '.length)))
    } else if (line.startsWith('rename to ')) {
      current.status = 'R'
      current.newPath = toPosixPath(unquoteGitPath(line.slice('rename to '.length)))
    } else if (line.startsWith('+++ b/')) {
      current.newPath = toPosixPath(unquoteGitPath(line.slice('+++ b/'.length)))
    } else if (line.startsWith('--- a/') && !current.newPath) {
      current.headerTarget = toPosixPath(unquoteGitPath(line.slice('--- a/'.length)))
    }
  }

  if (sections.length === 0) return null
  const exact =
    sections.find((s) => s.newPath === relPath) ??
    sections.find((s) => s.headerTarget === relPath) ??
    (sections.length === 1 ? sections[0] : null)
  if (!exact) return null
  return {
    status: exact.status,
    ...(exact.oldPath ? { oldPath: exact.oldPath } : {}),
  }
}

async function detectDefaultBaseRefName(repoRoot: string): Promise<string | null> {
  const candidates = await detectDefaultBaseRefCandidates(repoRoot)
  return candidates[0] ?? null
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

  if (requestedTarget) {
    if (compareMode === 'three-dot') {
      const mb = await runGit(repoRoot, ['merge-base', requestedTarget, sourceRef])
      if (mb.exitCode === 0) {
        const mergeBase = mb.stdout.toString('utf8').trim()
        if (mergeBase) {
          return {
            sourceRef,
            targetRef: requestedTarget,
            compareMode,
            mergeBase,
            fromRef: mergeBase,
          }
        }
      }
      const [verifySource, verifyTarget] = await Promise.all([
        runGit(repoRoot, ['rev-parse', '--verify', `${sourceRef}^{commit}`]),
        runGit(repoRoot, ['rev-parse', '--verify', `${requestedTarget}^{commit}`]),
      ])
      if (verifySource.exitCode !== 0) {
        return { status: 400, error: `sourceRef not found: ${sourceRef}` }
      }
      if (verifyTarget.exitCode !== 0) {
        return { status: 400, error: `targetRef not found: ${requestedTarget}` }
      }
      return {
        status: 400,
        error: `no common ancestor between ${requestedTarget} and ${sourceRef}; switch to two-dot compareMode`,
      }
    }

    // two-dot with explicit targetRef: verify both commits in one rev-parse call.
    const verifyBoth = await runGit(repoRoot, [
      'rev-parse',
      `${sourceRef}^{commit}`,
      `${requestedTarget}^{commit}`,
    ])
    if (verifyBoth.exitCode === 0) {
      return {
        sourceRef,
        targetRef: requestedTarget,
        compareMode,
        mergeBase: null,
        fromRef: requestedTarget,
      }
    }
    const [verifySource, verifyTarget] = await Promise.all([
      runGit(repoRoot, ['rev-parse', '--verify', `${sourceRef}^{commit}`]),
      runGit(repoRoot, ['rev-parse', '--verify', `${requestedTarget}^{commit}`]),
    ])
    if (verifySource.exitCode !== 0) {
      return { status: 400, error: `sourceRef not found: ${sourceRef}` }
    }
    if (verifyTarget.exitCode !== 0) {
      return { status: 400, error: `targetRef not found: ${requestedTarget}` }
    }
    return { status: 400, error: `targetRef not found: ${requestedTarget}` }
  }

  // Auto-detect targetRef.
  if (compareMode === 'two-dot') {
    const [verifySource, detected] = await Promise.all([
      runGit(repoRoot, ['rev-parse', '--verify', `${sourceRef}^{commit}`]),
      detectDefaultBaseRefName(repoRoot),
    ])
    if (verifySource.exitCode !== 0) {
      return { status: 400, error: `sourceRef not found: ${sourceRef}` }
    }
    if (!detected) {
      return {
        status: 400,
        error: 'unable to auto-detect targetRef; specify targetRef explicitly',
      }
    }
    return { sourceRef, targetRef: detected, compareMode, mergeBase: null, fromRef: detected }
  }

  const detected = await detectDefaultBaseRefName(repoRoot)
  if (!detected) {
    const verifySource = await runGit(repoRoot, ['rev-parse', '--verify', `${sourceRef}^{commit}`])
    if (verifySource.exitCode !== 0) {
      return { status: 400, error: `sourceRef not found: ${sourceRef}` }
    }
    return {
      status: 400,
      error: 'unable to auto-detect targetRef; specify targetRef explicitly',
    }
  }

  const mb = await runGit(repoRoot, ['merge-base', detected, sourceRef])
  const mergeBase = mb.exitCode === 0 ? mb.stdout.toString('utf8').trim() : ''
  if (!mergeBase) {
    const verifySource = await runGit(repoRoot, ['rev-parse', '--verify', `${sourceRef}^{commit}`])
    if (verifySource.exitCode !== 0) {
      return { status: 400, error: `sourceRef not found: ${sourceRef}` }
    }
    return {
      status: 400,
      error: `no common ancestor between ${detected} and ${sourceRef}; switch to two-dot compareMode`,
    }
  }
  return { sourceRef, targetRef: detected, compareMode, mergeBase, fromRef: mergeBase }
}

function parseDiffScope(raw?: string): GitDiffScope {
  if (raw === 'base') return 'base'
  if (raw === 'compare') return 'compare'
  return 'working'
}

async function collectDiffStatusFiles(
  repoRoot: string,
  rawNumstatStdout: Buffer,
  allowHostPaths: boolean,
  owning?: ProjectRoot,
): Promise<{
  files: GitChangedFile[]
  totalAdded: number
  totalRemoved: number
  truncated: boolean
}> {
  const statsMap = new Map<string, { added: number; removed: number; binary: boolean }>()
  const tokens = rawNumstatStdout.toString('utf8').split('\0')
  const candidates: {
    status: GitFileStatus
    filePath: string
    absPath: string
    oldPath?: string
    absOldPath?: string
  }[] = []
  let i = 0
  while (i < tokens.length) {
    const token = tokens[i]
    i++
    if (!token) continue
    if (token.startsWith(':')) {
      const lastSpace = token.lastIndexOf(' ')
      if (lastSpace < 0) continue
      const code = token.slice(lastSpace + 1)
      const status = mapNameStatusCode(code)
      let oldPath: string | undefined
      let filePath: string
      if (code.startsWith('R') || code.startsWith('C')) {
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
      continue
    }
    const tab1 = token.indexOf('\t')
    if (tab1 < 0) continue
    const tab2 = token.indexOf('\t', tab1 + 1)
    if (tab2 < 0) continue
    const rawAdded = token.slice(0, tab1)
    const rawRemoved = token.slice(tab1 + 1, tab2)
    let filePath = token.slice(tab2 + 1)
    if (filePath === '') {
      // For renames with -z, path field is empty and followed by oldPath\0newPath\0.
      i++
      filePath = tokens[i] ?? ''
      i++
    }
    if (!filePath) continue
    const binary = rawAdded === '-' || rawRemoved === '-'
    const added = binary ? 0 : Math.max(0, Number.parseInt(rawAdded, 10) || 0)
    const removed = binary ? 0 : Math.max(0, Number.parseInt(rawRemoved, 10) || 0)
    statsMap.set(filePath, { added, removed, binary })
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

async function resolveCommitDiffRange(
  repoRoot: string,
  rawCommitSha: string,
): Promise<{ commitSha: string; parentRef: string; isRootCommit: boolean } | FsBrowseError> {
  const trimmed = rawCommitSha.trim()
  if (!trimmed || !isValidGitRef(trimmed)) {
    return { status: 400, error: 'invalid commitSha' }
  }
  const commitRes = await runGit(repoRoot, ['rev-parse', '--verify', `${trimmed}^{commit}`])
  if (commitRes.timedOut) return { status: 504, error: 'git rev-parse timed out' }
  if (commitRes.exitCode !== 0) {
    return { status: 400, error: commitRes.stderr.trim() || `unknown commit: ${trimmed}` }
  }
  const resolvedSha = commitRes.stdout.toString('utf8').trim()
  if (!resolvedSha) {
    return { status: 400, error: `unknown commit: ${trimmed}` }
  }
  const parentRes = await runGit(repoRoot, ['rev-parse', '--verify', `${resolvedSha}^1`])
  if (parentRes.timedOut) return { status: 504, error: 'git rev-parse timed out' }
  if (parentRes.exitCode === 0) {
    const parentSha = parentRes.stdout.toString('utf8').trim()
    if (parentSha) {
      return { commitSha: resolvedSha, parentRef: parentSha, isRootCommit: false }
    }
  }
  return {
    commitSha: resolvedSha,
    parentRef: resolvedSha.length === 64 ? EMPTY_TREE_SHA256 : EMPTY_TREE_SHA1,
    isRootCommit: true,
  }
}

export async function listGitCommits(input: {
  path?: string
  scope?: string
  baseRef?: string
  sourceRef?: string
  targetRef?: string
  query?: string
  limit?: number
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  extraAllowedRoots?: string[]
}): Promise<GitCommitsResult | FsBrowseError> {
  const scope = parseDiffScope(input.scope)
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
  const { realDir } = accessRes
  const repoRoot = await detectRepoRoot(realDir)
  if (!repoRoot) {
    return {
      isGitRepo: false,
      repoRoot: realDir,
      baseRef: null,
      sourceRef: null,
      commits: [],
      truncated: false,
    }
  }

  const requestedSource = input.sourceRef?.trim() || 'HEAD'
  const headCheck = await runGit(repoRoot, ['rev-parse', '--verify', `${requestedSource}^{commit}`])
  if (headCheck.timedOut) return { status: 504, error: 'git rev-parse timed out' }
  if (headCheck.exitCode !== 0) {
    // Unborn repository or nonexistent source ref when default HEAD is absent.
    if (!input.sourceRef?.trim()) {
      return {
        isGitRepo: true,
        repoRoot,
        baseRef: null,
        sourceRef: 'HEAD',
        commits: [],
        truncated: false,
      }
    }
    return {
      status: 400,
      error: headCheck.stderr.trim() || `unknown sourceRef: ${requestedSource}`,
    }
  }
  const sourceCommitSha = headCheck.stdout.toString('utf8').trim()

  const rawLimit =
    typeof input.limit === 'number' && Number.isFinite(input.limit)
      ? input.limit
      : DEFAULT_COMMITS_LIMIT
  const limit = Math.min(MAX_COMMITS_LIMIT, Math.max(1, Math.floor(rawLimit)))
  const queryLower = (input.query ?? '').trim().toLowerCase()
  const fetchCount = queryLower ? MAX_COMMITS_LIMIT + 1 : limit + 1

  let resolvedBaseRef: string | null = null
  let logRange = requestedSource
  const explicitTarget = input.targetRef?.trim() || input.baseRef?.trim()

  if (scope === 'compare' || explicitTarget) {
    const compareTarget = explicitTarget || (await detectDefaultBaseRefName(repoRoot))
    if (compareTarget) {
      const targetCheck = await runGit(repoRoot, [
        'rev-parse',
        '--verify',
        `${compareTarget}^{commit}`,
      ])
      if (targetCheck.timedOut) return { status: 504, error: 'git rev-parse timed out' }
      if (targetCheck.exitCode === 0) {
        resolvedBaseRef = compareTarget
        logRange = `${compareTarget}..${requestedSource}`
      } else if (explicitTarget) {
        return {
          status: 400,
          error: targetCheck.stderr.trim() || `unknown baseRef: ${explicitTarget}`,
        }
      }
    }
  } else {
    const baseInfo = await resolveBaseRef(repoRoot)
    if (baseInfo && baseInfo.ref !== 'HEAD~1' && baseInfo.mergeBase !== sourceCommitSha) {
      resolvedBaseRef = baseInfo.ref
      logRange = `${baseInfo.mergeBase}..HEAD`
    } else if (baseInfo && baseInfo.ref !== 'HEAD~1') {
      resolvedBaseRef = baseInfo.ref
      logRange = 'HEAD'
    }
  }

  const logRes = await runGit(repoRoot, [
    'log',
    '-n',
    String(fetchCount),
    '--format=%H%x00%h%x00%s%x00%an%x00%ct%x00%P%x1e',
    logRange,
    '--',
  ])
  if (logRes.timedOut) return { status: 504, error: 'git log timed out' }
  if (logRes.exitCode !== 0) {
    return { status: 400, error: logRes.stderr.trim() || 'failed to list git commits' }
  }

  const rawRecords = logRes.stdout.toString('utf8').split('\x1e')
  const commits: GitCommitInfo[] = []
  let truncated = false

  for (const raw of rawRecords) {
    const record = raw.replace(/^\n+/, '')
    if (!record) continue
    const parts = record.split('\0')
    if (parts.length < 6) continue
    const sha = parts[0]?.trim() ?? ''
    const shortSha = parts[1]?.trim() ?? ''
    const subject = parts[2] ?? ''
    const authorName = parts[3] ?? ''
    const rawTs = Number.parseInt(parts[4] ?? '0', 10)
    const committedAt = Number.isFinite(rawTs) ? rawTs * 1000 : 0
    const parentsRaw = (parts[5] ?? '').trim()
    const parentCount = parentsRaw ? parentsRaw.split(/\s+/).filter(Boolean).length : 0
    if (!sha || !shortSha) continue
    if (queryLower) {
      const hay = `${sha} ${shortSha} ${subject} ${authorName}`.toLowerCase()
      if (!hay.includes(queryLower)) continue
    }
    if (commits.length >= limit) {
      truncated = true
      break
    }
    commits.push({
      sha,
      shortSha,
      subject,
      authorName,
      committedAt,
      parentCount,
    })
  }

  return {
    isGitRepo: true,
    repoRoot,
    baseRef: resolvedBaseRef,
    sourceRef: requestedSource,
    commits,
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
  commitSha?: string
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
  const requestedCommitSha = input.commitSha?.trim() || undefined
  if (requestedCommitSha && !isValidGitRef(requestedCommitSha)) {
    return { status: 400, error: 'invalid commitSha' }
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
      commitSha: null,
      scope,
      files: [],
      totalAdded: 0,
      totalRemoved: 0,
      truncated: false,
    }
  }

  if (requestedCommitSha) {
    const [commitRange, dirtyRes] = await Promise.all([
      resolveCommitDiffRange(repoRoot, requestedCommitSha),
      runGit(
        repoRoot,
        ['status', '--porcelain=v1', '-b', '-unormal', '-z'],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
    ])
    if ('error' in commitRange) return commitRange
    const parsedDirty = parsePorcelainV1BranchOutput(dirtyRes.stdout)
    const [diffRes, branch] = await Promise.all([
      runGit(
        repoRoot,
        ['diff', '-M', '--raw', '--numstat', '-z', commitRange.parentRef, commitRange.commitSha],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
      resolveBranchFromPorcelain(repoRoot, dirtyRes, parsedDirty),
    ])
    if (diffRes.timedOut) {
      return { status: 504, error: 'git diff timed out' }
    }
    if (diffRes.maxBufferExceeded) {
      return { status: 413, error: 'too many changes to list' }
    }
    if (diffRes.exitCode !== 0) {
      return { status: 400, error: diffRes.stderr.trim() || 'git diff failed' }
    }
    const { files, totalAdded, totalRemoved, truncated } = await collectDiffStatusFiles(
      repoRoot,
      diffRes.stdout,
      allowHostPaths,
      owning,
    )
    const uncommittedCount =
      dirtyRes.exitCode === 0 ? countPorcelainZTokens(parsedDirty.entryTokens) : 0
    return {
      isGitRepo: true,
      repoRoot,
      branch,
      checkedOutBranch: branch,
      baseRef: commitRange.isRootCommit ? null : commitRange.parentRef,
      sourceRef: commitRange.commitSha,
      targetRef: commitRange.isRootCommit ? null : commitRange.parentRef,
      mergeBase: null,
      compareMode: null,
      commitSha: commitRange.commitSha,
      workingTreeDirty: uncommittedCount > 0,
      uncommittedCount,
      scope,
      files,
      totalAdded,
      totalRemoved,
      truncated,
    }
  }

  if (scope === 'compare') {
    const [compare, dirtyRes] = await Promise.all([
      resolveCompareRefs(repoRoot, input),
      runGit(
        repoRoot,
        ['status', '--porcelain=v1', '-b', '-unormal', '-z'],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
    ])
    if ('error' in compare) return compare
    const parsedDirty = parsePorcelainV1BranchOutput(dirtyRes.stdout)
    const [diffRes, branch] = await Promise.all([
      runGit(
        repoRoot,
        ['diff', '-M', '--raw', '--numstat', '-z', compare.fromRef, compare.sourceRef],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
      resolveBranchFromPorcelain(repoRoot, dirtyRes, parsedDirty),
    ])
    if (diffRes.timedOut) {
      return { status: 504, error: 'git diff timed out' }
    }
    if (diffRes.maxBufferExceeded) {
      return { status: 413, error: 'too many changes to list' }
    }
    if (diffRes.exitCode !== 0) {
      return { status: 400, error: diffRes.stderr.trim() || 'git diff failed' }
    }
    const { files, totalAdded, totalRemoved, truncated } = await collectDiffStatusFiles(
      repoRoot,
      diffRes.stdout,
      allowHostPaths,
      owning,
    )
    const uncommittedCount =
      dirtyRes.exitCode === 0 ? countPorcelainZTokens(parsedDirty.entryTokens) : 0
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
    const [baseInfo, dirtyRes] = await Promise.all([
      resolveBaseRef(repoRoot, input.baseRef ?? input.targetRef),
      runGit(
        repoRoot,
        ['status', '--porcelain=v1', '-b', '-unormal', '-z'],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
    ])
    const parsedDirty = parsePorcelainV1BranchOutput(dirtyRes.stdout)
    if (!parsedDirty.headExists || !baseInfo) {
      const branch = await resolveBranchFromPorcelain(repoRoot, dirtyRes, parsedDirty)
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

    const [diffRes, branch] = await Promise.all([
      runGit(
        repoRoot,
        ['diff', '-M', '--raw', '--numstat', '-z', baseInfo.mergeBase],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
      resolveBranchFromPorcelain(repoRoot, dirtyRes, parsedDirty),
    ])
    if (diffRes.timedOut) {
      return { status: 504, error: 'git diff timed out' }
    }
    if (diffRes.maxBufferExceeded) {
      return { status: 413, error: 'too many changes to list' }
    }
    if (diffRes.exitCode !== 0) {
      return { status: 400, error: diffRes.stderr.trim() || 'git diff failed' }
    }
    const { files, totalAdded, totalRemoved, truncated } = await collectDiffStatusFiles(
      repoRoot,
      diffRes.stdout,
      allowHostPaths,
      owning,
    )
    const uncommittedCount =
      dirtyRes.exitCode === 0 ? countPorcelainZTokens(parsedDirty.entryTokens) : 0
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
  const [porcelainRes, initialNumstatRes] = await Promise.all([
    runGit(repoRoot, ['status', '--porcelain=v1', '-b', '-uall', '-z'], GIT_TIMEOUT_MS, maxBuffer),
    runGit(repoRoot, ['diff', '--numstat', '-z', 'HEAD'], GIT_TIMEOUT_MS, maxBuffer),
  ])
  if (porcelainRes.timedOut || initialNumstatRes.timedOut) {
    return { status: 504, error: 'git status timed out' }
  }
  if (porcelainRes.maxBufferExceeded || initialNumstatRes.maxBufferExceeded) {
    return { status: 413, error: 'too many changes to list' }
  }
  if (porcelainRes.exitCode !== 0) {
    return { status: 400, error: porcelainRes.stderr.trim() || 'git status failed' }
  }

  const parsedPorcelain = parsePorcelainV1BranchOutput(porcelainRes.stdout)
  const [numstatRes, branch] = await Promise.all([
    parsedPorcelain.headExists
      ? Promise.resolve(initialNumstatRes)
      : runGit(repoRoot, ['diff', '--cached', '--numstat', '-z'], GIT_TIMEOUT_MS, maxBuffer),
    resolveBranchFromPorcelain(repoRoot, porcelainRes, parsedPorcelain),
  ])
  if (numstatRes.timedOut) {
    return { status: 504, error: 'git status timed out' }
  }
  if (numstatRes.maxBufferExceeded) {
    return { status: 413, error: 'too many changes to list' }
  }

  const statsMap = parseNumstatZ(numstatRes.stdout)
  const tokens = parsedPorcelain.entryTokens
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
  commitSha?: string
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
  const requestedCommitSha = input.commitSha?.trim() || undefined
  if (requestedCommitSha && !isValidGitRef(requestedCommitSha)) {
    return { status: 400, error: 'invalid commitSha' }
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
  let resolvedCommitSha: string | null = null
  let diffArgs: string[]

  if (requestedCommitSha) {
    const commitRange = await resolveCommitDiffRange(repoRoot, requestedCommitSha)
    if ('error' in commitRange) return commitRange
    resolvedCommitSha = commitRange.commitSha
    resolvedSourceRef = commitRange.commitSha
    resolvedBaseRef = commitRange.isRootCommit ? null : commitRange.parentRef
    resolvedTargetRef = commitRange.isRootCommit ? null : commitRange.parentRef
    const pathspecs = oldRelPath && oldRelPath !== relPath ? [oldRelPath, relPath] : [relPath]
    diffArgs = [
      'diff',
      '--no-color',
      '-M',
      '--unified=3',
      commitRange.parentRef,
      commitRange.commitSha,
      '--',
      ...pathspecs,
    ]
  } else if (scope === 'working') {
    const statusRes = await runGit(repoRoot, [
      'status',
      '--porcelain=v1',
      '-b',
      '-z',
      '--',
      relPath,
    ])
    const parsedStatus = parsePorcelainV1BranchOutput(statusRes.stdout)
    const statusToken = parsedStatus.entryTokens[0] ?? ''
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
    const pathspecs = oldRelPath && oldRelPath !== relPath ? [oldRelPath, relPath] : [relPath]
    diffArgs = parsedStatus.headExists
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
      diffArgs = ['diff', '--no-color', '-M', '--unified=3', baseInfo.mergeBase, '--', ...pathspecs]
    }
  }

  const diffRes = await runGit(repoRoot, diffArgs, GIT_TIMEOUT_MS, maxBuffer)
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

  if (scope !== 'working' || resolvedCommitSha !== null) {
    const meta = parseUnifiedDiffFileMeta(headerPreview, relPath)
    if (meta) {
      fileStatus = meta.status
      if (meta.oldPath) resolvedOldPath = meta.oldPath
    }
  }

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
      ...(resolvedCommitSha ? { commitSha: resolvedCommitSha } : {}),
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
    ...(resolvedCommitSha ? { commitSha: resolvedCommitSha } : {}),
    ...(resolvedOldPath ? { oldPath: resolvedOldPath } : {}),
    binary: false,
    truncated: capped.truncated,
    added: counts.added,
    removed: counts.removed,
    diff: capped.text,
  }
}
