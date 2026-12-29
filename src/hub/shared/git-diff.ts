// Read-only git status and single-file diff helpers for Hub workspace routes.
import { execFile } from 'node:child_process'
import { lstat, open, realpath, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { relative, resolve, sep } from 'node:path'
import type { ProjectConfig } from '../../config/defaults.ts'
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

export type GitDiffScope = 'working' | 'base'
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
  baseRef: string | null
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
  binary: boolean
  truncated: boolean
  added: number
  removed: number
  diff: string
}

export const MAX_DIFF_BYTES = 512 * 1024
const GIT_TIMEOUT_MS = 10_000
const GIT_MAX_BUFFER = 4 * 1024 * 1024
const BINARY_PROBE_BYTES = 8192
const UNTRACKED_READ_CHUNK_BYTES = 64 * 1024
const MAX_STATUS_FILES = 500
const STATUS_CONCURRENCY = 16

export const CUSTOM_PATH_FORBIDDEN = 'admin permission required to inspect custom paths'
export const SENSITIVE_FILE_BLOCKED = 'access to sensitive or credential files is blocked'

function errorCode(e: unknown): string | undefined {
  return (e as { code?: string } | null)?.code
}

export function toPosixPath(p: string): string {
  return sep === '/' ? p : p.split(sep).join('/')
}

export function isValidGitRef(ref: string): boolean {
  const trimmed = ref.trim()
  if (!trimmed || trimmed.startsWith('-')) return false
  if (/[\0\r\n\s~^:?*[\]\\]/.test(trimmed)) return false
  if (trimmed.includes('..') || trimmed.includes('@{')) return false
  return true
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

export async function resolveDirectoryAccess(input: {
  path?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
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
    const roots = await resolveProjectRoots(input.projects ?? [], home)
    const realProbe = await realpathLoose(target)
    owning = findOwningProject(realProbe, roots)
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

export async function getGitStatus(input: {
  path?: string
  scope?: string
  baseRef?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  maxBuffer?: number
}): Promise<GitStatusResult | FsBrowseError> {
  const scope: GitDiffScope = input.scope === 'base' ? 'base' : 'working'
  const maxBuffer = input.maxBuffer ?? GIT_MAX_BUFFER
  if (input.baseRef !== undefined && input.baseRef.trim() && !isValidGitRef(input.baseRef)) {
    return { status: 400, error: 'invalid baseRef' }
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
      baseRef: null,
      scope,
      files: [],
      totalAdded: 0,
      totalRemoved: 0,
      truncated: false,
    }
  }

  const [branch, headExists] = await Promise.all([detectBranch(repoRoot), hasHeadCommit(repoRoot)])

  if (scope === 'base') {
    if (!headExists) {
      return {
        isGitRepo: true,
        repoRoot,
        branch,
        baseRef: null,
        scope,
        files: [],
        totalAdded: 0,
        totalRemoved: 0,
        truncated: false,
      }
    }
    const baseInfo = await resolveBaseRef(repoRoot, input.baseRef)
    if (!baseInfo) {
      return {
        isGitRepo: true,
        repoRoot,
        branch,
        baseRef: null,
        scope,
        files: [],
        totalAdded: 0,
        totalRemoved: 0,
        truncated: false,
      }
    }

    const [nameStatusRes, numstatRes] = await Promise.all([
      runGit(
        repoRoot,
        ['diff', '--name-status', '-z', baseInfo.mergeBase],
        GIT_TIMEOUT_MS,
        maxBuffer,
      ),
      runGit(repoRoot, ['diff', '--numstat', '-z', baseInfo.mergeBase], GIT_TIMEOUT_MS, maxBuffer),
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
    const statsMap = parseNumstatZ(numstatRes.stdout)
    const tokens = nameStatusRes.stdout.toString('utf8').split('\0')
    const candidates: {
      status: GitFileStatus
      filePath: string
      absPath: string
      oldPath?: string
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
      candidates.push({ status, filePath, absPath, oldPath })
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
        batch.map((c) => isAllowedRepoFile(c.absPath, allowHostPaths, owning)),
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
    return {
      isGitRepo: true,
      repoRoot,
      branch,
      baseRef: baseInfo.ref,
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
    baseRef: null,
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
  scope?: string
  baseRef?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  maxBuffer?: number
}): Promise<GitFileDiffResult | FsBrowseError> {
  const scope: GitDiffScope = input.scope === 'base' ? 'base' : 'working'
  const maxBuffer = input.maxBuffer ?? GIT_MAX_BUFFER
  if (input.baseRef !== undefined && input.baseRef.trim() && !isValidGitRef(input.baseRef)) {
    return { status: 400, error: 'invalid baseRef' }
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

  const candidateAbs = rawFile.startsWith('/') ? resolve(rawFile) : resolve(repoRoot, rawFile)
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

  // Determine status of this file.
  const statusRes = await runGit(repoRoot, ['status', '--porcelain=v1', '-z', '--', relPath])
  const statusToken = statusRes.stdout.toString('utf8').split('\0')[0] ?? ''
  const fileStatus: GitFileStatus =
    statusToken.length >= 2 ? mapPorcelainStatus(statusToken.slice(0, 2)) : 'M'

  if (scope === 'working' && fileStatus === '?') {
    const synthesized = await synthesizeUntrackedDiff(candidateAbs, relPath)
    if ('error' in synthesized) return synthesized
    return {
      repoRoot,
      filePath: relPath,
      absolutePath: candidateAbs,
      status: '?',
      scope,
      baseRef: null,
      binary: synthesized.binary,
      truncated: synthesized.truncated,
      added: synthesized.added,
      removed: 0,
      diff: synthesized.diff,
    }
  }

  let resolvedBaseRef: string | null = null
  let diffArgs: string[]
  if (scope === 'base') {
    const baseInfo = await resolveBaseRef(repoRoot, input.baseRef)
    if (!baseInfo) {
      return {
        repoRoot,
        filePath: relPath,
        absolutePath: candidateAbs,
        status: fileStatus,
        scope,
        baseRef: null,
        binary: false,
        truncated: false,
        added: 0,
        removed: 0,
        diff: '',
      }
    }
    resolvedBaseRef = baseInfo.ref
    diffArgs = ['diff', '--no-color', '--unified=3', baseInfo.mergeBase, '--', relPath]
  } else {
    const headExists = await hasHeadCommit(repoRoot)
    diffArgs = headExists
      ? ['diff', '--no-color', '--unified=3', 'HEAD', '--', relPath]
      : ['diff', '--cached', '--no-color', '--unified=3', '--', relPath]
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
  if (looksLikeBinaryDiff(headerPreview)) {
    return {
      repoRoot,
      filePath: relPath,
      absolutePath: candidateAbs,
      status: fileStatus,
      scope,
      baseRef: resolvedBaseRef,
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
    binary: false,
    truncated: capped.truncated,
    added: counts.added,
    removed: counts.removed,
    diff: capped.text,
  }
}
