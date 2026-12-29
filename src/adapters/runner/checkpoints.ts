// Private Git ref checkpoint capture, diff detection, rewind, and ref pruning.
// Uses temporary GIT_INDEX_FILE plumbing so HEAD, active branches, the user's staging index,
// git stash entries, and .gitignore'd build/dependency artifacts are never altered.
import { execFile, spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { access, mkdtemp, rm, rmdir } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { dirname, join, resolve, sep } from 'node:path'
import { promisify } from 'node:util'
import type { CheckpointCaptured, CheckpointKind } from '../../protocol/assignment.ts'
import { cleanEnv } from './agents/cli-agent.ts'

const execFileAsync = promisify(execFile)

export const CHECKPOINT_REF_PREFIX = 'refs/superagent/checkpoints/'

const GIT_MAX_BUFFER = 32 * 1024 * 1024
const GIT_STDIN_TIMEOUT_MS = 30_000
const REWIND_DELETE_CONCURRENCY = 32

function gitEnv(extra?: Record<string, string>): NodeJS.ProcessEnv {
  return {
    ...cleanEnv(),
    GIT_TERMINAL_PROMPT: '0',
    ...extra,
  }
}

async function runGit(
  cwd: string,
  args: string[],
  envExtra?: Record<string, string>,
): Promise<string> {
  const { stdout } = await execFileAsync('git', ['-C', cwd, ...args], {
    env: gitEnv(envExtra),
    maxBuffer: GIT_MAX_BUFFER,
  })
  return stdout
}

async function runGitWithStdin(
  cwd: string,
  args: string[],
  stdin: string,
  envExtra?: Record<string, string>,
  timeoutMs = GIT_STDIN_TIMEOUT_MS,
): Promise<string> {
  return new Promise((resolvePromise, rejectPromise) => {
    const child = spawn('git', ['-C', cwd, ...args], {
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

async function withTempIndex<T>(fn: (indexFile: string) => Promise<T>): Promise<T> {
  const dir = await mkdtemp(join(tmpdir(), 'sa-git-cp-'))
  const indexFile = join(dir, 'index')
  try {
    return await fn(indexFile)
  } finally {
    await rm(dir, { recursive: true, force: true })
  }
}

async function populateWorkingTreeIndex(repoRoot: string, indexFile: string): Promise<void> {
  const env = { GIT_INDEX_FILE: indexFile }
  const head = await resolveHeadSha(repoRoot)
  if (head) {
    await runGit(repoRoot, ['read-tree', head], env)
  }
  await runGit(repoRoot, ['add', '-A'], env)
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

export async function rewindGitCheckpoint(args: {
  workspaceDir: string
  ref: string
}): Promise<{ ok: true } | { ok: false; error: string }> {
  if (!isValidCheckpointRef(args.ref)) {
    return { ok: false, error: `invalid checkpoint ref: ${args.ref}` }
  }
  const repoRoot = await resolveGitRepoRoot(args.workspaceDir)
  if (!repoRoot) {
    return { ok: false, error: `workspace is not a Git repository: ${args.workspaceDir}` }
  }
  try {
    await runGit(repoRoot, ['rev-parse', '--verify', `${args.ref}^{tree}`])
  } catch {
    return { ok: false, error: `checkpoint ref not found: ${args.ref}` }
  }

  try {
    await withTempIndex(async (currentIndex) => {
      await withTempIndex(async (targetIndex) => {
        await populateWorkingTreeIndex(repoRoot, currentIndex)
        await runGit(repoRoot, ['read-tree', args.ref], { GIT_INDEX_FILE: targetIndex })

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
