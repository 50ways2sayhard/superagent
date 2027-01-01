// Private Git ref checkpoint capture, diff detection, rewind, and ref pruning.
// Uses temporary GIT_INDEX_FILE plumbing so HEAD, active branches, the user's staging index,
// git stash entries, and .gitignore'd build/dependency artifacts are never altered.
import { execFile, spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { access, mkdir, mkdtemp, rm, rmdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join, resolve, sep } from 'node:path'
import { promisify } from 'node:util'
import type {
  CheckpointCaptured,
  CheckpointDiffFile,
  CheckpointFileStatus,
  CheckpointKind,
} from '../../protocol/assignment.ts'
import { cleanEnv } from './agents/cli-agent.ts'

const execFileAsync = promisify(execFile)

export const CHECKPOINT_REF_PREFIX = 'refs/superagent/checkpoints/'

export const DEFAULT_CHECKPOINT_DIFF_MAX_BYTES = 256 * 1024

const GIT_MAX_BUFFER = 32 * 1024 * 1024
const GIT_TIMEOUT_MS = 20_000
const GIT_STDIN_TIMEOUT_MS = 30_000
const GIT_SHA_RE = /^[0-9a-f]{40,64}$/i
const REWIND_DELETE_CONCURRENCY = 32

function gitEnv(extra?: Record<string, string>): NodeJS.ProcessEnv {
  return {
    ...cleanEnv(),
    GIT_TERMINAL_PROMPT: '0',
    ...extra,
  }
}

const SAFE_GIT_CONFIG_ARGS = [
  '-c',
  'core.fsmonitor=false',
  '-c',
  'core.hooksPath=/dev/null',
  '-c',
  'protocol.ext.allow=never',
] as const

async function runGit(
  cwd: string,
  args: string[],
  envExtra?: Record<string, string>,
): Promise<string> {
  const { stdout } = await execFileAsync('git', ['-C', cwd, ...SAFE_GIT_CONFIG_ARGS, ...args], {
    env: gitEnv(envExtra),
    maxBuffer: GIT_MAX_BUFFER,
    timeout: GIT_TIMEOUT_MS,
  })
  return stdout
}

function runGitDiffBounded(
  cwd: string,
  args: string[],
  envExtra: Record<string, string>,
  maxCaptureBytes: number,
  timeoutMs = GIT_TIMEOUT_MS,
): Promise<{ stdout: string; exceededCap: boolean }> {
  return new Promise((resolvePromise, rejectPromise) => {
    const child = spawn(
      'git',
      ['-C', cwd, '--no-optional-locks', ...SAFE_GIT_CONFIG_ARGS, '--literal-pathspecs', ...args],
      {
        env: gitEnv(envExtra),
        stdio: ['ignore', 'pipe', 'pipe'],
      },
    )

    const chunks: Buffer[] = []
    let capturedBytes = 0
    let exceededCap = false
    let timedOut = false
    let settled = false
    let killTimer: ReturnType<typeof setTimeout> | undefined
    const stderrChunks: Buffer[] = []
    let stderrBytes = 0

    const finish = (err?: Error) => {
      if (settled) return
      settled = true
      clearTimeout(timeoutTimer)
      if (killTimer) clearTimeout(killTimer)
      if (err) {
        rejectPromise(err)
      } else {
        resolvePromise({
          stdout: Buffer.concat(chunks).toString('utf8'),
          exceededCap,
        })
      }
    }

    const terminateChild = () => {
      try {
        child.kill('SIGTERM')
      } catch {
        // Ignore if already exited.
      }
      if (!killTimer) {
        killTimer = setTimeout(() => {
          try {
            child.kill('SIGKILL')
          } catch {
            // Ignore.
          }
        }, 1500)
        killTimer.unref?.()
      }
    }

    const timeoutTimer = setTimeout(() => {
      timedOut = true
      terminateChild()
    }, timeoutMs)
    timeoutTimer.unref?.()

    child.stdout.on('data', (chunk: Buffer) => {
      if (exceededCap) return
      const remaining = maxCaptureBytes - capturedBytes
      if (remaining <= 0) {
        exceededCap = true
        terminateChild()
        return
      }
      if (chunk.length > remaining) {
        chunks.push(chunk.subarray(0, remaining))
        capturedBytes += remaining
        exceededCap = true
        terminateChild()
        return
      }
      chunks.push(chunk)
      capturedBytes += chunk.length
    })

    child.stderr.on('data', (chunk: Buffer) => {
      if (stderrBytes >= 4096) return
      const take = chunk.subarray(0, 4096 - stderrBytes)
      stderrChunks.push(take)
      stderrBytes += take.length
    })

    child.on('error', (err) => finish(err))
    child.on('close', (code) => {
      if (timedOut) {
        finish(new Error(`git diff timed out after ${timeoutMs}ms`))
        return
      }
      if (exceededCap || code === 0) {
        finish()
        return
      }
      const stderrText = Buffer.concat(stderrChunks).toString('utf8').trim()
      finish(new Error(stderrText || `git diff exited with code ${code ?? 'unknown'}`))
    })
  })
}

async function runGitWithStdin(
  cwd: string,
  args: string[],
  stdin: string,
  envExtra?: Record<string, string>,
  timeoutMs = GIT_STDIN_TIMEOUT_MS,
): Promise<string> {
  return new Promise((resolvePromise, rejectPromise) => {
    const child = spawn('git', ['-C', cwd, ...SAFE_GIT_CONFIG_ARGS, ...args], {
      env: gitEnv(envExtra),
      stdio: ['pipe', 'pipe', 'pipe'],
    })
    const stdoutChunks: Buffer[] = []
    const stderrChunks: Buffer[] = []
    let stdoutBytes = 0
    let stderrBytes = 0
    let settled = false

    const finish = (cb: () => void) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      cb()
    }

    const timer = setTimeout(() => {
      child.kill()
      finish(() => {
        rejectPromise(new Error(`git ${args[0] ?? ''} timed out after ${timeoutMs}ms`))
      })
    }, timeoutMs)

    child.stdout.on('data', (chunk: Buffer) => {
      stdoutBytes += chunk.length
      if (stdoutBytes > GIT_MAX_BUFFER) {
        child.kill()
        finish(() => {
          rejectPromise(new Error(`git ${args[0] ?? ''} stdout maxBuffer length exceeded`))
        })
        return
      }
      stdoutChunks.push(chunk)
    })
    child.stderr.on('data', (chunk: Buffer) => {
      stderrBytes += chunk.length
      if (stderrBytes > GIT_MAX_BUFFER) {
        child.kill()
        finish(() => {
          rejectPromise(new Error(`git ${args[0] ?? ''} stderr maxBuffer length exceeded`))
        })
        return
      }
      stderrChunks.push(chunk)
    })
    child.stdin.on('error', () => {
      // Ignore EPIPE if git exits before consuming stdin; close handler reports the failure.
    })
    child.on('error', (err) => {
      finish(() => rejectPromise(err))
    })
    child.on('close', (code, signal) => {
      finish(() => {
        const stdout = Buffer.concat(stdoutChunks).toString('utf8')
        if (code === 0) {
          resolvePromise(stdout)
          return
        }
        const stderr = Buffer.concat(stderrChunks).toString('utf8').trim()
        const reason = signal ? `signal ${signal}` : `exit code ${code}`
        rejectPromise(new Error(stderr || `git ${args[0] ?? ''} failed with ${reason}`))
      })
    })

    child.stdin.end(stdin)
  })
}

function sanitizeRefSegment(value: string): string {
  const cleaned = value
    .replace(/[^a-zA-Z0-9._-]/g, '_')
    .replace(/\.{2,}/g, '_')
    .replace(/^\.+|\.+$/g, '')
  return cleaned || 'ticket'
}

function hasControlChar(value: string): boolean {
  for (let i = 0; i < value.length; i++) {
    const code = value.charCodeAt(i)
    if (code <= 0x1f || code === 0x7f) return true
  }
  return false
}

export function isValidCheckpointRef(ref: string): boolean {
  return (
    ref.startsWith(CHECKPOINT_REF_PREFIX) &&
    ref.length > CHECKPOINT_REF_PREFIX.length &&
    !hasControlChar(ref) &&
    !ref.includes('..') &&
    !ref.includes('@{') &&
    !ref.includes('//') &&
    !ref.endsWith('/') &&
    !ref.endsWith('.lock') &&
    !ref.includes('.lock/') &&
    !/[\s~^:?*[\\]/.test(ref)
  )
}

export async function resolveGitRepoRoot(dir: string): Promise<string | null> {
  if (!dir) return null
  try {
    await access(dir)
    const inside = (await runGit(dir, ['rev-parse', '--is-inside-work-tree'])).trim()
    if (inside !== 'true') return null
    const top = (await runGit(dir, ['rev-parse', '--show-toplevel'])).trim()
    return top || null
  } catch {
    return null
  }
}

async function resolveHeadSha(repoRoot: string): Promise<string | null> {
  try {
    const sha = (await runGit(repoRoot, ['rev-parse', '--verify', 'HEAD'])).trim()
    return sha || null
  } catch {
    return null
  }
}

async function resolveGitCommonDir(repoRoot: string): Promise<string> {
  const raw = (
    await runGit(repoRoot, ['--no-optional-locks', 'rev-parse', '--git-common-dir'])
  ).trim()
  return resolve(repoRoot, raw || '.git')
}

async function withTempIndex<T>(
  fn: (indexFile: string, tempDir: string) => Promise<T>,
): Promise<T> {
  const dir = await mkdtemp(join(tmpdir(), 'sa-git-cp-'))
  const indexFile = join(dir, 'index')
  try {
    return await fn(indexFile, dir)
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
}

async function populateWorkingTreeIndex(
  repoRoot: string,
  indexFile: string,
  extraEnv?: Record<string, string>,
): Promise<void> {
  const env = { ...extraEnv, GIT_INDEX_FILE: indexFile }
  const head = await resolveHeadSha(repoRoot)
  if (head) {
    await runGit(repoRoot, ['--no-optional-locks', 'read-tree', head], env)
  }
  await runGit(repoRoot, ['--no-optional-locks', 'add', '-A'], env)
}

export async function computeWorkingTreeSha(dir: string): Promise<string | null> {
  const repoRoot = await resolveGitRepoRoot(dir)
  if (!repoRoot) return null
  return withTempIndex(async (indexFile) => {
    await populateWorkingTreeIndex(repoRoot, indexFile)
    const treeSha = (await runGit(repoRoot, ['write-tree'], { GIT_INDEX_FILE: indexFile })).trim()
    return treeSha || null
  })
}

export async function countTreeChangedFiles(
  dir: string,
  fromTreeSha: string,
  toTreeSha: string,
  opts?: { repoRoot?: string },
): Promise<number | null> {
  if (!GIT_SHA_RE.test(fromTreeSha) || !GIT_SHA_RE.test(toTreeSha)) return null
  if (fromTreeSha === toTreeSha) return 0
  const repoRoot = opts?.repoRoot ?? (await resolveGitRepoRoot(dir))
  if (!repoRoot) return null
  try {
    const out = await runGit(repoRoot, [
      '--no-optional-locks',
      'diff-tree',
      '--no-commit-id',
      '--name-only',
      '-r',
      '-z',
      '--no-renames',
      fromTreeSha,
      toTreeSha,
      '--',
    ])
    if (!out) return 0
    return out.split('\0').filter((p) => p.length > 0).length
  } catch {
    return null
  }
}

function mapGitStatus(code: string): CheckpointFileStatus {
  const ch = code.charAt(0).toUpperCase()
  if (ch === 'A') return 'added'
  if (ch === 'D') return 'deleted'
  return 'modified'
}

function parseNameStatusZ(raw: string): Map<string, CheckpointFileStatus> {
  const map = new Map<string, CheckpointFileStatus>()
  if (!raw) return map
  const parts = raw.split('\0')
  for (let i = 0; i + 1 < parts.length; i += 2) {
    const status = parts[i]
    const path = parts[i + 1]
    if (!status || !path) continue
    map.set(path, mapGitStatus(status))
  }
  return map
}

interface NumstatEntry {
  path: string
  additions: number
  deletions: number
  binary: boolean
}

function parseNumstatZ(raw: string): NumstatEntry[] {
  const entries: NumstatEntry[] = []
  if (!raw) return entries
  const parts = raw.split('\0')
  for (const part of parts) {
    if (!part) continue
    const firstTab = part.indexOf('\t')
    if (firstTab === -1) continue
    const secondTab = part.indexOf('\t', firstTab + 1)
    if (secondTab === -1) continue
    const addRaw = part.slice(0, firstTab)
    const delRaw = part.slice(firstTab + 1, secondTab)
    const path = part.slice(secondTab + 1)
    if (!path) continue
    const binary = addRaw === '-' && delRaw === '-'
    entries.push({
      path,
      additions: binary ? 0 : Math.max(0, Number.parseInt(addRaw, 10) || 0),
      deletions: binary ? 0 : Math.max(0, Number.parseInt(delRaw, 10) || 0),
      binary,
    })
  }
  return entries
}

function extractHunksFromFileDiff(rawFileDiff: string): string {
  const normalized = rawFileDiff.replace(/\r\n/g, '\n')
  const hunkIdx = normalized.indexOf('\n@@ ')
  if (hunkIdx !== -1) {
    return normalized.slice(hunkIdx + 1).trimEnd()
  }
  if (normalized.startsWith('@@ ')) {
    return normalized.trimEnd()
  }
  return ''
}

function splitBatchUnifiedDiff(raw: string): Map<string, string> {
  const out = new Map<string, string>()
  if (!raw) return out
  const sections = raw.split(/^diff --git /m)
  for (const section of sections) {
    if (!section.trim()) continue
    const nl = section.indexOf('\n')
    const header = (nl === -1 ? section : section.slice(0, nl)).replace(/\r$/, '')
    // With core.quotePath=false, --src-prefix=a/, --dst-prefix=b/, and --no-renames, header is `a/<path> b/<path>`.
    const match = /^a\/(.+) b\/(.+)$/.exec(header)
    if (!match) continue
    // Split on the midpoint if paths match: a/<p> b/<p>
    const full = header
    const sep = ' b/'
    let path: string | null = null
    let searchFrom = 2
    while (searchFrom < full.length) {
      const idx = full.indexOf(sep, searchFrom)
      if (idx === -1) break
      const left = full.slice(2, idx)
      const right = full.slice(idx + sep.length)
      if (left === right) {
        path = left
        break
      }
      searchFrom = idx + 1
    }
    if (!path) path = match[2]
    out.set(path, extractHunksFromFileDiff(section))
  }
  return out
}

function truncateUtf8ByLine(text: string, maxBytes: number): { text: string; truncated: boolean } {
  if (maxBytes <= 0) return { text: '', truncated: text.length > 0 }
  if (Buffer.byteLength(text, 'utf8') <= maxBytes) return { text, truncated: false }
  const lines = text.split('\n')
  const kept: string[] = []
  let used = 0
  for (const line of lines) {
    const lineBytes = Buffer.byteLength(kept.length > 0 ? `\n${line}` : line, 'utf8')
    if (used + lineBytes > maxBytes) {
      break
    }
    kept.push(line)
    used += lineBytes
  }
  return { text: kept.join('\n'), truncated: true }
}

export async function diffGitCheckpoint(args: {
  workspaceDir: string
  ref: string
  maxBytes?: number
}): Promise<
  | {
      ok: true
      files: CheckpointDiffFile[]
      totalAdditions: number
      totalDeletions: number
      truncated: boolean
    }
  | { ok: false; error: string }
> {
  if (!isValidCheckpointRef(args.ref)) {
    return { ok: false, error: `invalid checkpoint ref: ${args.ref}` }
  }
  const repoRoot = await resolveGitRepoRoot(args.workspaceDir)
  if (!repoRoot) {
    return { ok: false, error: `workspace is not a Git repository: ${args.workspaceDir}` }
  }
  let targetTreeSha: string
  try {
    targetTreeSha = (await runGit(repoRoot, ['rev-parse', '--verify', `${args.ref}^{tree}`])).trim()
  } catch {
    return { ok: false, error: `checkpoint ref not found: ${args.ref}` }
  }

  const maxBytes =
    args.maxBytes !== undefined && Number.isFinite(args.maxBytes) && args.maxBytes >= 0
      ? Math.floor(args.maxBytes)
      : DEFAULT_CHECKPOINT_DIFF_MAX_BYTES

  try {
    const gitCommonDir = await resolveGitCommonDir(repoRoot)
    return await withTempIndex(async (currentIndex, tempDir) => {
      const tempObjectDir = join(tempDir, 'objects')
      await mkdir(tempObjectDir, { recursive: true })
      const readOnlyEnv: Record<string, string> = {
        GIT_INDEX_FILE: currentIndex,
        GIT_OBJECT_DIRECTORY: tempObjectDir,
        GIT_ALTERNATE_OBJECT_DIRECTORIES: join(gitCommonDir, 'objects'),
      }

      await populateWorkingTreeIndex(repoRoot, currentIndex, readOnlyEnv)
      const currentTreeSha = (
        await runGit(repoRoot, ['--no-optional-locks', 'write-tree'], readOnlyEnv)
      ).trim()

      if (targetTreeSha === currentTreeSha) {
        return {
          ok: true as const,
          files: [],
          totalAdditions: 0,
          totalDeletions: 0,
          truncated: false,
        }
      }

      const [nameStatusRaw, numstatRaw] = await Promise.all([
        runGit(
          repoRoot,
          [
            '--no-optional-locks',
            'diff-tree',
            '-r',
            '--no-commit-id',
            '--name-status',
            '-z',
            '--no-renames',
            targetTreeSha,
            currentTreeSha,
            '--',
          ],
          readOnlyEnv,
        ),
        runGit(
          repoRoot,
          [
            '--no-optional-locks',
            'diff-tree',
            '-r',
            '--no-commit-id',
            '--numstat',
            '-z',
            '--no-renames',
            targetTreeSha,
            currentTreeSha,
            '--',
          ],
          readOnlyEnv,
        ),
      ])

      const statusMap = parseNameStatusZ(nameStatusRaw)
      const numstats = parseNumstatZ(numstatRaw)
      const numstatByPath = new Map(numstats.map((n) => [n.path, n]))

      // Preserve deterministic order from name-status (sorted by path).
      const orderedPaths =
        statusMap.size > 0 ? Array.from(statusMap.keys()) : numstats.map((n) => n.path)

      const nonBinaryPaths: string[] = []
      let estimatedChangedLines = 0
      for (const p of orderedPaths) {
        const ns = numstatByPath.get(p)
        if (!ns?.binary) {
          nonBinaryPaths.push(p)
          estimatedChangedLines += (ns?.additions ?? 0) + (ns?.deletions ?? 0)
        }
      }

      const diffBaseArgs = [
        '-c',
        'core.quotePath=false',
        'diff',
        '--no-ext-diff',
        '--no-color',
        '--no-renames',
        '--no-textconv',
        '--src-prefix=a/',
        '--dst-prefix=b/',
        '-U3',
        targetTreeSha,
        currentTreeSha,
        '--',
      ]

      let batchDiffs: Map<string, string> | null = null
      if (
        maxBytes > 0 &&
        nonBinaryPaths.length > 0 &&
        nonBinaryPaths.length <= 100 &&
        estimatedChangedLines <= 12000
      ) {
        try {
          const batchCap = maxBytes + 64 * 1024
          const rawBatch = await runGitDiffBounded(
            repoRoot,
            [...diffBaseArgs, ...nonBinaryPaths],
            readOnlyEnv,
            batchCap,
          )
          if (!rawBatch.exceededCap) {
            batchDiffs = splitBatchUnifiedDiff(rawBatch.stdout)
          }
        } catch {
          batchDiffs = null
        }
      }

      let remainingBytes = maxBytes
      let overallTruncated = false
      let totalAdditions = 0
      let totalDeletions = 0
      const files: CheckpointDiffFile[] = []

      for (const path of orderedPaths) {
        const status = statusMap.get(path) ?? 'modified'
        const ns = numstatByPath.get(path)
        const binary = ns?.binary ?? false
        const additions = ns?.additions ?? 0
        const deletions = ns?.deletions ?? 0
        totalAdditions += additions
        totalDeletions += deletions

        if (binary) {
          files.push({
            path,
            status,
            additions: 0,
            deletions: 0,
            binary: true,
            diff: '',
            truncated: false,
          })
          continue
        }

        if (remainingBytes <= 0) {
          overallTruncated = true
          files.push({
            path,
            status,
            additions,
            deletions,
            binary: false,
            diff: '',
            truncated: true,
          })
          continue
        }

        let fileDiff: string
        let streamExceeded = false
        if (batchDiffs !== null && batchDiffs.has(path)) {
          fileDiff = batchDiffs.get(path) ?? ''
        } else {
          try {
            const singleCap = remainingBytes + 8 * 1024
            const rawSingle = await runGitDiffBounded(
              repoRoot,
              [...diffBaseArgs, path],
              readOnlyEnv,
              singleCap,
            )
            streamExceeded = rawSingle.exceededCap
            fileDiff = extractHunksFromFileDiff(rawSingle.stdout)
          } catch {
            overallTruncated = true
            files.push({
              path,
              status,
              additions,
              deletions,
              binary: false,
              diff: '',
              truncated: true,
            })
            continue
          }
        }

        const bounded = truncateUtf8ByLine(fileDiff, remainingBytes)
        const fileTruncated = bounded.truncated || streamExceeded
        const usedBytes = Buffer.byteLength(bounded.text, 'utf8')
        remainingBytes = Math.max(0, remainingBytes - usedBytes)
        if (fileTruncated) {
          overallTruncated = true
          remainingBytes = 0
        }

        files.push({
          path,
          status,
          additions,
          deletions,
          binary: false,
          diff: bounded.text,
          truncated: fileTruncated,
        })
      }

      return {
        ok: true as const,
        files,
        totalAdditions,
        totalDeletions,
        truncated: overallTruncated,
      }
    })
  } catch (e) {
    return { ok: false, error: e instanceof Error ? e.message : String(e) }
  }
}

export async function hasGitUncommittedChanges(dir: string): Promise<boolean> {
  const repoRoot = await resolveGitRepoRoot(dir)
  if (!repoRoot) return false
  try {
    const status = await runGit(repoRoot, ['status', '--porcelain'])
    return status.trim().length > 0
  } catch {
    return false
  }
}

export async function captureGitCheckpoint(args: {
  dir: string
  ticketId: string
  kind: CheckpointKind
  now?: number
}): Promise<CheckpointCaptured | null> {
  const repoRoot = await resolveGitRepoRoot(args.dir)
  if (!repoRoot) return null

  const createdAt = args.now ?? Date.now()
  const id = `cp_${createdAt}_${randomUUID().slice(0, 8)}`
  const ref = `${CHECKPOINT_REF_PREFIX}${sanitizeRefSegment(args.ticketId)}/${id}`

  return withTempIndex(async (indexFile) => {
    const idxEnv = { GIT_INDEX_FILE: indexFile }
    await populateWorkingTreeIndex(repoRoot, indexFile)
    const treeSha = (await runGit(repoRoot, ['write-tree'], idxEnv)).trim()
    const headSha = await resolveHeadSha(repoRoot)

    const commitArgs = ['commit-tree', treeSha]
    if (headSha) commitArgs.push('-p', headSha)
    commitArgs.push('-m', `SuperAgent ${args.kind} checkpoint ${id} for ${args.ticketId}`)

    const commitSha = (
      await runGit(repoRoot, commitArgs, {
        GIT_AUTHOR_NAME: 'SuperAgent',
        GIT_AUTHOR_EMAIL: 'superagent@local',
        GIT_COMMITTER_NAME: 'SuperAgent',
        GIT_COMMITTER_EMAIL: 'superagent@local',
      })
    ).trim()

    await runGit(repoRoot, ['update-ref', ref, commitSha])

    return {
      id,
      ref,
      commitSha,
      treeSha,
      workspaceDir: repoRoot,
      createdAt,
      kind: args.kind,
    }
  })
}

async function listIndexFiles(repoRoot: string, indexFile: string): Promise<string[]> {
  const out = await runGit(repoRoot, ['ls-files', '-z'], { GIT_INDEX_FILE: indexFile })
  if (!out) return []
  return out.split('\0').filter((p) => p.length > 0)
}

export async function runWithConcurrency<T>(
  items: readonly T[],
  concurrency: number,
  fn: (item: T) => Promise<void>,
): Promise<void> {
  if (items.length === 0) return
  const workerCount = Math.min(Math.max(1, concurrency), items.length)
  let nextIndex = 0
  let failed = false
  let firstErr: unknown
  const workers = Array.from({ length: workerCount }, async () => {
    while (!failed && nextIndex < items.length) {
      const index = nextIndex++
      try {
        await fn(items[index])
      } catch (err) {
        if (!failed) {
          failed = true
          firstErr = err
        }
        return
      }
    }
  })
  await Promise.allSettled(workers)
  if (failed) throw firstErr
}

function pathDepth(p: string): number {
  return p.split(sep).length
}

async function pruneEmptyParentDirs(
  deletedPaths: readonly string[],
  repoRoot: string,
): Promise<void> {
  const rootResolved = resolve(repoRoot)
  const rootPrefix = rootResolved.endsWith(sep) ? rootResolved : `${rootResolved}${sep}`
  const candidateDirs = new Set<string>()

  for (const filePath of deletedPaths) {
    let current = dirname(resolve(filePath))
    while (current !== rootResolved && current.startsWith(rootPrefix)) {
      if (candidateDirs.has(current)) break
      candidateDirs.add(current)
      current = dirname(current)
    }
  }

  const sortedDirs = [...candidateDirs].sort((a, b) => pathDepth(b) - pathDepth(a))
  for (const dir of sortedDirs) {
    try {
      await rmdir(dir)
    } catch {
      // Best-effort cleanup: ignore non-empty, already-removed, locked, or read-only
      // directories (ENOENT/ENOTEMPTY/ENOTDIR/EEXIST/EBUSY/EPERM/EACCES) so rewind completes.
    }
  }
}

export async function restoreTreeToWorkspace(args: {
  workspaceDir: string
  treeIsh: string
}): Promise<{ ok: true } | { ok: false; error: string }> {
  const isRef = isValidCheckpointRef(args.treeIsh)
  const isSha = GIT_SHA_RE.test(args.treeIsh)
  if (!isRef && !isSha) {
    return { ok: false, error: `invalid tree-ish: ${args.treeIsh}` }
  }
  const repoRoot = await resolveGitRepoRoot(args.workspaceDir)
  if (!repoRoot) {
    return { ok: false, error: `workspace is not a Git repository: ${args.workspaceDir}` }
  }
  try {
    await runGit(repoRoot, ['rev-parse', '--verify', `${args.treeIsh}^{tree}`])
  } catch {
    return { ok: false, error: `checkpoint ref or tree not found: ${args.treeIsh}` }
  }

  try {
    await withTempIndex(async (currentIndex) => {
      await withTempIndex(async (targetIndex) => {
        await populateWorkingTreeIndex(repoRoot, currentIndex)
        await runGit(repoRoot, ['read-tree', args.treeIsh], { GIT_INDEX_FILE: targetIndex })

        const currentFiles = await listIndexFiles(repoRoot, currentIndex)
        const targetFiles = new Set(await listIndexFiles(repoRoot, targetIndex))

        // Remove non-ignored files created after the target checkpoint.
        // Ignored files (e.g. node_modules/, dist/) are never in currentFiles and stay untouched.
        const pathsToDelete: string[] = []
        for (const relPath of currentFiles) {
          if (targetFiles.has(relPath)) continue
          pathsToDelete.push(join(repoRoot, relPath))
        }
        await runWithConcurrency(pathsToDelete, REWIND_DELETE_CONCURRENCY, async (absPath) => {
          await rm(absPath, { recursive: true, force: true })
        })
        await pruneEmptyParentDirs(pathsToDelete, repoRoot)

        // Restore all files from the target checkpoint tree into the working directory
        // using the temporary index so the user's .git/index, HEAD, and branches stay untouched.
        if (targetFiles.size > 0) {
          await runGit(repoRoot, ['checkout-index', '-a', '-f'], { GIT_INDEX_FILE: targetIndex })
        }
      })
    })
    return { ok: true }
  } catch (e) {
    return { ok: false, error: e instanceof Error ? e.message : String(e) }
  }
}

export async function rewindGitCheckpoint(args: {
  workspaceDir: string
  ref: string
}): Promise<{ ok: true } | { ok: false; error: string }> {
  if (!isValidCheckpointRef(args.ref)) {
    return { ok: false, error: `invalid checkpoint ref: ${args.ref}` }
  }
  return restoreTreeToWorkspace({ workspaceDir: args.workspaceDir, treeIsh: args.ref })
}

export async function deleteGitCheckpointRefs(args: {
  workspaceDir: string
  refs: string[]
}): Promise<void> {
  if (args.refs.length === 0) return
  const validRefs = [...new Set(args.refs.filter(isValidCheckpointRef))]
  if (validRefs.length === 0) return
  const repoRoot = await resolveGitRepoRoot(args.workspaceDir)
  if (!repoRoot) return

  const payload = validRefs.map((ref) => `delete ${ref}\0\0`).join('')
  try {
    await runGitWithStdin(repoRoot, ['update-ref', '--no-deref', '--stdin', '-z'], payload)
  } catch {
    for (const ref of validRefs) {
      try {
        await runGit(repoRoot, ['update-ref', '--no-deref', '-d', ref])
      } catch {
        // Ignore already-deleted refs.
      }
    }
  }
}
