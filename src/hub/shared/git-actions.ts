// Guarded git write actions and `gh` CLI pull request helpers for Hub workspace routes.
import { execFile } from 'node:child_process'
import { lstat, unlink } from 'node:fs/promises'
import { dirname, relative, resolve } from 'node:path'
import type { ProjectConfig } from '../../config/defaults.ts'
import { SAFE_GIT_CONFIG_ARGS, SAFE_GIT_HOOK_PRESERVING_ARGS } from '../../protocol/git-diff.ts'
import {
  realpathLoose,
  selectGuardBase,
  type FsBrowseError,
  type ProjectRoot,
} from './fs-browse.ts'
import {
  CUSTOM_PATH_FORBIDDEN,
  detectBranch,
  detectRepoRoot,
  isValidGitRef,
  resolveDirectoryAccess,
  SENSITIVE_FILE_BLOCKED,
  toPosixPath,
} from './git-diff.ts'
import { isPathInside, isSensitiveFilePath } from './path-guard.ts'

export interface ExecCommandResult {
  stdout: string
  stderr: string
  exitCode: number
  timedOut: boolean
  enoent: boolean
}

export type ExecCommandFn = (
  binary: 'git' | 'gh',
  cwd: string,
  args: string[],
  timeoutMs?: number,
) => Promise<ExecCommandResult>

export interface GitMutationResult {
  ok: true
  repoRoot: string
  branch: string | null
  commitSha?: string
  summary?: string
}

export type PrCheckConclusion = 'pass' | 'fail' | 'pending' | 'neutral'

export interface PrCheckItem {
  name: string
  status: string
  conclusion: PrCheckConclusion
  detailsUrl?: string
}

export interface PullRequestInfo {
  number: number
  title: string
  url: string
  state: string
  isDraft: boolean
  headRefName: string
  baseRefName: string
  mergeable: string
  reviewDecision: string
  checks: PrCheckItem[]
  checksPassed: number
  checksFailed: number
  checksPending: number
  checksTotal: number
}

export interface PrStatusResult {
  isGitRepo: boolean
  repoRoot: string
  branch: string | null
  ghAvailable: boolean
  ghAuthenticated: boolean
  ghNotice?: string
  pr: PullRequestInfo | null
}

export interface PrCreateResult {
  ok: true
  repoRoot: string
  url: string
  number?: number
  pr: PullRequestInfo | null
}

export interface PrMergeResult {
  ok: true
  repoRoot: string
  merged: boolean
  message: string
}

export interface PrReviewComment {
  id: string
  databaseId?: number
  author: string
  authorAssociation?: string
  isBot: boolean
  body: string
  url?: string
  createdAt: string
  updatedAt?: string
}

export interface PrReviewThread {
  id: string
  path: string
  line: number | null
  originalLine: number | null
  diffSide: 'LEFT' | 'RIGHT'
  isResolved: boolean
  isOutdated: boolean
  resolvedBy?: string
  commentsTruncated?: boolean
  comments: PrReviewComment[]
}

export interface PrReviewThreadsResult {
  isGitRepo: boolean
  repoRoot: string
  branch: string | null
  ghAvailable: boolean
  ghAuthenticated: boolean
  ghNotice?: string
  prNumber: number | null
  prUrl?: string
  truncated?: boolean
  threads: PrReviewThread[]
  unresolvedCount: number
  outdatedCount: number
  resolvedCount: number
}

export interface PrReviewReplyResult {
  ok: true
  repoRoot: string
  threadId: string
  comment: PrReviewComment
}

export interface PrReviewResolveResult {
  ok: true
  repoRoot: string
  threadId: string
  isResolved: boolean
}

export interface GithubRepoItem {
  nameWithOwner: string
  name: string
  cloneUrl: string
  sshUrl?: string
  url: string
  defaultBranch: string | null
  visibility: string
  updatedAt: string | null
  description?: string
}

export interface GithubReposResult {
  ghAvailable: boolean
  ghAuthenticated: boolean
  ghNotice?: string
  truncated: boolean
  repos: GithubRepoItem[]
}

const LOCAL_GIT_TIMEOUT_MS = 15_000
const NETWORK_TIMEOUT_MS = 30_000
const CMD_MAX_BUFFER = 2 * 1024 * 1024

const VALID_MERGE_METHODS = new Set(['merge', 'squash', 'rebase'])

const HOOK_AWARE_GIT_SUBCOMMANDS = new Set(['commit', 'push'])

export function defaultExecCommand(
  binary: 'git' | 'gh',
  cwd: string,
  args: string[],
  timeoutMs = LOCAL_GIT_TIMEOUT_MS,
): Promise<ExecCommandResult> {
  const effectiveArgs =
    binary === 'git'
      ? [
          ...(HOOK_AWARE_GIT_SUBCOMMANDS.has(args[0] ?? '')
            ? SAFE_GIT_HOOK_PRESERVING_ARGS
            : SAFE_GIT_CONFIG_ARGS),
          ...args,
        ]
      : args
  return new Promise((resolvePromise) => {
    execFile(
      binary,
      effectiveArgs,
      {
        cwd,
        timeout: timeoutMs,
        maxBuffer: CMD_MAX_BUFFER,
        encoding: 'utf8',
        env: {
          ...process.env,
          GIT_TERMINAL_PROMPT: '0',
          GH_PROMPT_DISABLED: '1',
          GH_DEBUG: '',
          LC_ALL: 'C',
        },
      },
      (err, stdout, stderr) => {
        const outStr = typeof stdout === 'string' ? stdout : String(stdout ?? '')
        const errStr = typeof stderr === 'string' ? stderr : String(stderr ?? '')
        if (!err) {
          resolvePromise({
            stdout: outStr,
            stderr: errStr,
            exitCode: 0,
            timedOut: false,
            enoent: false,
          })
          return
        }
        const errCode = (err as { code?: string | number }).code
        const enoent = errCode === 'ENOENT'
        const killed = (err as { killed?: boolean }).killed === true
        const signal = (err as { signal?: string }).signal
        const code = typeof errCode === 'number' ? errCode : 1
        resolvePromise({
          stdout: outStr,
          stderr: errStr || err.message,
          exitCode: code,
          timedOut: !enoent && (killed || signal === 'SIGTERM'),
          enoent,
        })
      },
    )
  })
}

function isStrictBranchName(value: string): boolean {
  const trimmed = value.trim()
  if (!isValidGitRef(trimmed)) return false
  // Disallow refspec force-push prefix `+` and colon refspecs.
  if (trimmed.startsWith('+') || trimmed.includes(':')) return false
  return true
}

function isStrictRemoteName(value: string): boolean {
  const trimmed = value.trim()
  if (!trimmed || trimmed.startsWith('-')) return false
  // Disallow slashes and path-like remote values (e.g. `/tmp/other-repo`).
  return /^[A-Za-z0-9._-]+$/.test(trimmed)
}

interface PorcelainEntry {
  xy: string
  path: string
  oldPath?: string
}

function parsePorcelainZ(stdout: string): PorcelainEntry[] {
  const entries: PorcelainEntry[] = []
  const parts = stdout.split('\0')
  let i = 0
  while (i < parts.length) {
    const token = parts[i]
    i++
    if (!token || token.length < 4) continue
    const xy = token.slice(0, 2)
    const filePath = token.slice(3)
    if (!filePath) continue
    let oldPath: string | undefined
    if (xy[0] === 'R' || xy[0] === 'C' || xy[1] === 'R' || xy[1] === 'C') {
      oldPath = parts[i] || undefined
      i++
    }
    entries.push({ xy, path: filePath, ...(oldPath ? { oldPath } : {}) })
  }
  return entries
}

async function resolveRepoContext(input: {
  path?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
}): Promise<
  | {
      repoRoot: string
      owning?: ProjectRoot
      allowHostPaths: boolean
    }
  | FsBrowseError
> {
  const accessRes = await resolveDirectoryAccess(input)
  if ('error' in accessRes) return accessRes
  const { realDir, owning } = accessRes
  const allowHostPaths = input.allowHostPaths ?? true
  const repoRoot = await detectRepoRoot(realDir)
  if (!repoRoot) {
    return { status: 400, error: 'path is not a git repository' }
  }
  if (!allowHostPaths && (!owning || !isPathInside(repoRoot, owning.dir))) {
    return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
  }
  return { repoRoot, owning, allowHostPaths }
}

async function validateRepoFilePath(
  repoRoot: string,
  rawFile: string,
  allowHostPaths: boolean,
  owning?: ProjectRoot,
): Promise<{ relPath: string; absPath: string } | FsBrowseError> {
  const trimmed = rawFile.trim()
  if (!trimmed) {
    return { status: 400, error: 'filePath is required' }
  }
  const candidateAbs = trimmed.startsWith('/') ? resolve(trimmed) : resolve(repoRoot, trimmed)
  if (!isPathInside(candidateAbs, repoRoot)) {
    return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
  }
  const realParent = await realpathLoose(dirname(candidateAbs))
  if (!isPathInside(realParent, repoRoot)) {
    return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
  }
  const realFile = await realpathLoose(candidateAbs)
  if (!isPathInside(realFile, repoRoot)) {
    return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
  }
  const guardBase = owning ? selectGuardBase(candidateAbs, owning.dir, owning.rawDir) : repoRoot
  if (!allowHostPaths) {
    if (!owning || !isPathInside(candidateAbs, owning.dir)) {
      return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
    if (!isPathInside(realParent, owning.dir) || !isPathInside(realFile, owning.dir)) {
      return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
  }
  if (
    isSensitiveFilePath(candidateAbs, guardBase) ||
    isSensitiveFilePath(realFile, owning ? owning.dir : repoRoot)
  ) {
    return { status: 403, error: SENSITIVE_FILE_BLOCKED, code: 'SENSITIVE_FILE_BLOCKED' }
  }
  const relPath = toPosixPath(relative(repoRoot, candidateAbs))
  if (!relPath || relPath.startsWith('..')) {
    return { status: 400, error: 'invalid filePath' }
  }
  return { relPath, absPath: candidateAbs }
}

const STAGE_BATCH_SIZE = 200

async function stageAllValidatedFiles(
  run: ExecCommandFn,
  ctx: { repoRoot: string; owning?: ProjectRoot; allowHostPaths: boolean },
): Promise<FsBrowseError | null> {
  const statusRes = await run(
    'git',
    ctx.repoRoot,
    ['status', '--porcelain=v1', '-uall', '-z'],
    LOCAL_GIT_TIMEOUT_MS,
  )
  if (statusRes.timedOut) return { status: 504, error: 'git status timed out' }
  if (statusRes.exitCode !== 0) {
    return { status: 400, error: statusRes.stderr.trim() || 'git status failed' }
  }
  const entries = parsePorcelainZ(statusRes.stdout)
  if (entries.length === 0) return null

  const toStage: string[] = []
  const seen = new Set<string>()
  for (const entry of entries) {
    // Validate every entry.path and entry.oldPath so sensitive files and path
    // escapes remain blocked even when already staged.
    const checkedPath = await validateRepoFilePath(
      ctx.repoRoot,
      entry.path,
      ctx.allowHostPaths,
      ctx.owning,
    )
    if ('error' in checkedPath) return checkedPath
    if (entry.oldPath) {
      const checkedOld = await validateRepoFilePath(
        ctx.repoRoot,
        entry.oldPath,
        ctx.allowHostPaths,
        ctx.owning,
      )
      if ('error' in checkedOld) return checkedOld
    }

    // Only pass entry.path (never oldPath) to `git add -A -- ...` when there
    // are unstaged changes (`??` or non-space working-tree column `xy[1]`).
    // Staged deletions (`D `) and staged renames (`R `) have no unstaged change
    // on `oldPath` and would otherwise fail `git add` with exit 128.
    const hasUnstagedChange = entry.xy === '??' || (entry.xy.length >= 2 && entry.xy[1] !== ' ')
    if (hasUnstagedChange && !seen.has(checkedPath.relPath)) {
      seen.add(checkedPath.relPath)
      toStage.push(checkedPath.relPath)
    }
  }
  if (toStage.length === 0) return null

  for (let i = 0; i < toStage.length; i += STAGE_BATCH_SIZE) {
    const batch = toStage.slice(i, i + STAGE_BATCH_SIZE)
    const addRes = await run(
      'git',
      ctx.repoRoot,
      ['add', '-A', '--', ...batch],
      LOCAL_GIT_TIMEOUT_MS,
    )
    if (addRes.timedOut) return { status: 504, error: 'git add timed out' }
    if (addRes.exitCode !== 0) {
      return { status: 400, error: addRes.stderr.trim() || 'git add failed' }
    }
  }
  return null
}

export async function stageGitFiles(input: {
  path?: string
  filePaths?: string[]
  all?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<GitMutationResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  if (input.all === true) {
    const err = await stageAllValidatedFiles(run, ctx)
    if (err) return err
  } else {
    const rawList = Array.isArray(input.filePaths) ? input.filePaths : []
    if (rawList.length === 0) {
      return { status: 400, error: 'filePaths is required when all is not true' }
    }
    const relPaths: string[] = []
    for (const raw of rawList) {
      if (typeof raw !== 'string') return { status: 400, error: 'invalid filePath' }
      const checked = await validateRepoFilePath(ctx.repoRoot, raw, ctx.allowHostPaths, ctx.owning)
      if ('error' in checked) return checked
      relPaths.push(checked.relPath)
    }
    const res = await run('git', ctx.repoRoot, ['add', '--', ...relPaths], LOCAL_GIT_TIMEOUT_MS)
    if (res.timedOut) return { status: 504, error: 'git add timed out' }
    if (res.exitCode !== 0) {
      return { status: 400, error: res.stderr.trim() || 'git add failed' }
    }
  }
  const branch = await detectBranch(ctx.repoRoot)
  return { ok: true, repoRoot: ctx.repoRoot, branch }
}

export async function unstageGitFiles(input: {
  path?: string
  filePaths?: string[]
  all?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<GitMutationResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  const headCheck = await run('git', ctx.repoRoot, ['rev-parse', '--verify', 'HEAD'])
  const hasHead = headCheck.exitCode === 0

  const relPaths: string[] = []
  if (input.all !== true) {
    const rawList = Array.isArray(input.filePaths) ? input.filePaths : []
    if (rawList.length === 0) {
      return { status: 400, error: 'filePaths is required when all is not true' }
    }
    for (const raw of rawList) {
      if (typeof raw !== 'string') return { status: 400, error: 'invalid filePath' }
      const checked = await validateRepoFilePath(ctx.repoRoot, raw, ctx.allowHostPaths, ctx.owning)
      if ('error' in checked) return checked
      relPaths.push(checked.relPath)
    }
  }

  const args = hasHead
    ? input.all === true
      ? ['reset', 'HEAD']
      : ['reset', 'HEAD', '--', ...relPaths]
    : input.all === true
      ? ['rm', '-r', '--cached', '.']
      : ['rm', '--cached', '--', ...relPaths]

  const res = await run('git', ctx.repoRoot, args, LOCAL_GIT_TIMEOUT_MS)
  if (res.timedOut) return { status: 504, error: 'git unstage timed out' }
  if (res.exitCode !== 0) {
    return { status: 400, error: res.stderr.trim() || 'git unstage failed' }
  }
  const branch = await detectBranch(ctx.repoRoot)
  return { ok: true, repoRoot: ctx.repoRoot, branch }
}

export async function revertGitFile(input: {
  path?: string
  filePath?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<GitMutationResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  const checked = await validateRepoFilePath(
    ctx.repoRoot,
    input.filePath ?? '',
    ctx.allowHostPaths,
    ctx.owning,
  )
  if ('error' in checked) return checked

  // Reject directories before touching index or disk.
  try {
    const st = await lstat(checked.absPath)
    if (st.isDirectory()) {
      return { status: 400, error: 'cannot revert a directory; specify a file path' }
    }
  } catch (e) {
    const code = (e as { code?: string } | null)?.code
    if (code && code !== 'ENOENT') {
      return { status: 400, error: 'unable to inspect target path' }
    }
  }

  // Run without pathspec so git's rename detection can pair `newPath` with `oldPath`.
  const statusRes = await run(
    'git',
    ctx.repoRoot,
    ['status', '--porcelain=v1', '-uall', '-z'],
    LOCAL_GIT_TIMEOUT_MS,
  )
  if (statusRes.timedOut) return { status: 504, error: 'git status timed out' }
  if (statusRes.exitCode !== 0) {
    return { status: 400, error: statusRes.stderr.trim() || 'git status failed' }
  }

  const entries = parsePorcelainZ(statusRes.stdout)
  const entry = entries.find((e) => e.path === checked.relPath)
  if (!entry) {
    return { status: 400, error: 'file has no local changes to revert' }
  }
  const { xy } = entry

  if (xy === '??') {
    const realParent = await realpathLoose(dirname(checked.absPath))
    if (!isPathInside(realParent, ctx.repoRoot)) {
      return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
    try {
      await unlink(checked.absPath)
    } catch (e) {
      const msg = e instanceof Error ? e.message : 'failed to remove untracked file'
      return { status: 400, error: msg }
    }
    const branch = await detectBranch(ctx.repoRoot)
    return {
      ok: true,
      repoRoot: ctx.repoRoot,
      branch,
      summary: `Removed untracked file ${checked.relPath}`,
    }
  }

  // Handle staged renames (`R`): restore oldPath from HEAD before removing newPath.
  if ((xy[0] === 'R' || xy[1] === 'R') && entry.oldPath) {
    const checkedOld = await validateRepoFilePath(
      ctx.repoRoot,
      entry.oldPath,
      ctx.allowHostPaths,
      ctx.owning,
    )
    if ('error' in checkedOld) return checkedOld

    const resetRes = await run(
      'git',
      ctx.repoRoot,
      ['reset', 'HEAD', '--', checked.relPath, checkedOld.relPath],
      LOCAL_GIT_TIMEOUT_MS,
    )
    if (resetRes.timedOut) return { status: 504, error: 'git reset timed out' }
    if (resetRes.exitCode !== 0) {
      return { status: 400, error: resetRes.stderr.trim() || 'git reset failed' }
    }

    const checkoutOldRes = await run(
      'git',
      ctx.repoRoot,
      ['checkout', 'HEAD', '--', checkedOld.relPath],
      LOCAL_GIT_TIMEOUT_MS,
    )
    if (checkoutOldRes.timedOut) return { status: 504, error: 'git revert timed out' }
    if (checkoutOldRes.exitCode !== 0) {
      return { status: 400, error: checkoutOldRes.stderr.trim() || 'git revert failed' }
    }

    if (checked.relPath !== checkedOld.relPath) {
      const newHeadTypeRes = await run(
        'git',
        ctx.repoRoot,
        ['cat-file', '-t', `HEAD:${checked.relPath}`],
        LOCAL_GIT_TIMEOUT_MS,
      )
      const newHeadType = newHeadTypeRes.exitCode === 0 ? newHeadTypeRes.stdout.trim() : ''
      if (newHeadType === 'blob') {
        const checkoutNewRes = await run(
          'git',
          ctx.repoRoot,
          ['checkout', 'HEAD', '--', checked.relPath],
          LOCAL_GIT_TIMEOUT_MS,
        )
        if (checkoutNewRes.timedOut) return { status: 504, error: 'git revert timed out' }
        if (checkoutNewRes.exitCode !== 0) {
          return { status: 400, error: checkoutNewRes.stderr.trim() || 'git revert failed' }
        }
      } else {
        const realParent = await realpathLoose(dirname(checked.absPath))
        if (!isPathInside(realParent, ctx.repoRoot)) {
          return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
        }
        try {
          await unlink(checked.absPath)
        } catch {
          // New path may already have been removed.
        }
      }
    }

    const branch = await detectBranch(ctx.repoRoot)
    return {
      ok: true,
      repoRoot: ctx.repoRoot,
      branch,
      summary: `Reverted rename ${checkedOld.relPath} -> ${checked.relPath}`,
    }
  }

  // Verify object type in HEAD so tracked directories (`tree`) are never wiped.
  const headTypeRes = await run(
    'git',
    ctx.repoRoot,
    ['cat-file', '-t', `HEAD:${checked.relPath}`],
    LOCAL_GIT_TIMEOUT_MS,
  )
  const headType = headTypeRes.exitCode === 0 ? headTypeRes.stdout.trim() : ''
  if (headType === 'tree') {
    return { status: 400, error: 'cannot revert a directory; specify a file path' }
  }

  // If staged as newly added (not a blob in HEAD), unstage and remove from worktree.
  if (headType !== 'blob') {
    const rmRes = await run(
      'git',
      ctx.repoRoot,
      ['rm', '--cached', '-f', '--', checked.relPath],
      LOCAL_GIT_TIMEOUT_MS,
    )
    if (rmRes.timedOut) return { status: 504, error: 'git unstage timed out' }
    if (rmRes.exitCode !== 0) {
      return { status: 400, error: rmRes.stderr.trim() || 'git rm --cached failed' }
    }
    const realParent = await realpathLoose(dirname(checked.absPath))
    if (!isPathInside(realParent, ctx.repoRoot)) {
      return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
    }
    try {
      await unlink(checked.absPath)
    } catch {
      // File may already be deleted.
    }
    const branch = await detectBranch(ctx.repoRoot)
    return {
      ok: true,
      repoRoot: ctx.repoRoot,
      branch,
      summary: `Reverted added file ${checked.relPath}`,
    }
  }

  // Reset index entry if staged, then restore working tree from HEAD.
  const resetRes = await run(
    'git',
    ctx.repoRoot,
    ['reset', 'HEAD', '--', checked.relPath],
    LOCAL_GIT_TIMEOUT_MS,
  )
  if (resetRes.timedOut) return { status: 504, error: 'git reset timed out' }
  if (resetRes.exitCode !== 0) {
    return { status: 400, error: resetRes.stderr.trim() || 'git reset failed' }
  }
  const checkoutRes = await run(
    'git',
    ctx.repoRoot,
    ['checkout', 'HEAD', '--', checked.relPath],
    LOCAL_GIT_TIMEOUT_MS,
  )
  if (checkoutRes.timedOut) return { status: 504, error: 'git revert timed out' }
  if (checkoutRes.exitCode !== 0) {
    return { status: 400, error: checkoutRes.stderr.trim() || 'git revert failed' }
  }
  const branch = await detectBranch(ctx.repoRoot)
  return {
    ok: true,
    repoRoot: ctx.repoRoot,
    branch,
    summary: `Reverted ${checked.relPath}`,
  }
}

export async function commitGitChanges(input: {
  path?: string
  message?: string
  stageAll?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<GitMutationResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const message = input.message?.trim() ?? ''
  if (!message) {
    return { status: 400, error: 'commit message is required' }
  }
  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  if (input.stageAll === true) {
    const err = await stageAllValidatedFiles(run, ctx)
    if (err) return err
  }

  const commitRes = await run('git', ctx.repoRoot, ['commit', '-m', message], LOCAL_GIT_TIMEOUT_MS)
  if (commitRes.timedOut) return { status: 504, error: 'git commit timed out' }
  if (commitRes.exitCode !== 0) {
    const combined = [commitRes.stderr.trim(), commitRes.stdout.trim()].filter(Boolean).join('\n')
    return { status: 400, error: combined || 'git commit failed' }
  }

  const shaRes = await run('git', ctx.repoRoot, ['rev-parse', '--short', 'HEAD'])
  const commitSha = shaRes.exitCode === 0 ? shaRes.stdout.trim() : undefined
  const branch = await detectBranch(ctx.repoRoot)
  return {
    ok: true,
    repoRoot: ctx.repoRoot,
    branch,
    commitSha,
    summary: commitRes.stdout.trim().split('\n')[0] || 'Committed changes',
  }
}

export async function pushGitBranch(input: {
  path?: string
  remote?: string
  branch?: string
  setUpstream?: boolean
  force?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<GitMutationResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  if (input.force === true) {
    return { status: 400, error: 'force push is blocked' }
  }
  const remote = input.remote?.trim() || 'origin'
  if (!isStrictRemoteName(remote)) {
    return { status: 400, error: 'invalid remote name' }
  }
  if (input.branch !== undefined && input.branch.trim() && !isStrictBranchName(input.branch)) {
    return { status: 400, error: 'invalid branch name' }
  }

  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  const remoteCheck = await run(
    'git',
    ctx.repoRoot,
    ['remote', 'get-url', '--', remote],
    LOCAL_GIT_TIMEOUT_MS,
  )
  if (remoteCheck.timedOut) return { status: 504, error: 'git remote check timed out' }
  if (remoteCheck.exitCode !== 0) {
    return { status: 400, error: `unknown git remote: ${remote}` }
  }

  const detectedBranch = await detectBranch(ctx.repoRoot)
  const targetBranch = input.branch?.trim() || detectedBranch
  if (!targetBranch || targetBranch.startsWith('HEAD (')) {
    return { status: 400, error: 'cannot push detached HEAD; specify a branch' }
  }
  if (!isStrictBranchName(targetBranch)) {
    return { status: 400, error: 'invalid branch name' }
  }

  const args: string[] = ['push']
  if (input.setUpstream !== false) {
    args.push('-u')
  }
  args.push('--', remote, `refs/heads/${targetBranch}`)

  const pushRes = await run('git', ctx.repoRoot, args, NETWORK_TIMEOUT_MS)
  if (pushRes.timedOut) return { status: 504, error: 'git push timed out' }
  if (pushRes.exitCode !== 0) {
    const errText = pushRes.stderr.trim() || pushRes.stdout.trim() || 'git push failed'
    return { status: 400, error: errText }
  }
  return {
    ok: true,
    repoRoot: ctx.repoRoot,
    branch: targetBranch,
    summary:
      pushRes.stderr.trim() || pushRes.stdout.trim() || `Pushed ${targetBranch} to ${remote}`,
  }
}

function classifyCheckConclusion(rawStatus: string, rawConclusion: string): PrCheckConclusion {
  const conclusion = rawConclusion.toUpperCase()
  const status = rawStatus.toUpperCase()
  if (conclusion === 'SUCCESS') return 'pass'
  if (
    conclusion === 'FAILURE' ||
    conclusion === 'ERROR' ||
    conclusion === 'TIMED_OUT' ||
    conclusion === 'CANCELLED' ||
    conclusion === 'ACTION_REQUIRED' ||
    conclusion === 'STARTUP_FAILURE'
  ) {
    return 'fail'
  }
  if (conclusion === 'SKIPPED' || conclusion === 'NEUTRAL' || conclusion === 'STALE') {
    return 'neutral'
  }
  if (
    status === 'IN_PROGRESS' ||
    status === 'QUEUED' ||
    status === 'PENDING' ||
    status === 'EXPECTED' ||
    status === 'WAITING' ||
    status === 'REQUESTED' ||
    conclusion === 'EXPECTED' ||
    conclusion === ''
  ) {
    return 'pending'
  }
  return 'neutral'
}

interface RawCheckEntry {
  name?: string
  context?: string
  status?: string
  state?: string
  conclusion?: string
  detailsUrl?: string
  targetUrl?: string
}

interface RawPrJson {
  number?: number
  title?: string
  url?: string
  state?: string
  isDraft?: boolean
  headRefName?: string
  baseRefName?: string
  mergeable?: string
  reviewDecision?: string
  statusCheckRollup?: RawCheckEntry[]
}

function parsePrJson(raw: string): PullRequestInfo | null {
  let data: RawPrJson
  try {
    data = JSON.parse(raw) as RawPrJson
  } catch {
    return null
  }
  if (typeof data.number !== 'number' || !data.url) return null
  const rollup = Array.isArray(data.statusCheckRollup) ? data.statusCheckRollup : []
  const checks: PrCheckItem[] = []
  let checksPassed = 0
  let checksFailed = 0
  let checksPending = 0

  for (const entry of rollup) {
    const name = (entry.name ?? entry.context ?? '').trim()
    if (!name) continue
    const status = (entry.status ?? entry.state ?? '').trim()
    const conclusionRaw = (entry.conclusion ?? entry.state ?? '').trim()
    const conclusion = classifyCheckConclusion(status, conclusionRaw)
    if (conclusion === 'pass') checksPassed++
    else if (conclusion === 'fail') checksFailed++
    else if (conclusion === 'pending') checksPending++
    checks.push({
      name,
      status: status || conclusionRaw || 'UNKNOWN',
      conclusion,
      ...(entry.detailsUrl || entry.targetUrl
        ? { detailsUrl: entry.detailsUrl ?? entry.targetUrl }
        : {}),
    })
  }

  return {
    number: data.number,
    title: (data.title ?? '').trim(),
    url: data.url.trim(),
    state: (data.state ?? 'OPEN').trim().toUpperCase(),
    isDraft: data.isDraft === true,
    headRefName: (data.headRefName ?? '').trim(),
    baseRefName: (data.baseRefName ?? '').trim(),
    mergeable: (data.mergeable ?? 'UNKNOWN').trim().toUpperCase(),
    reviewDecision: (data.reviewDecision ?? '').trim().toUpperCase(),
    checks,
    checksPassed,
    checksFailed,
    checksPending,
    checksTotal: checks.length,
  }
}

const PR_VIEW_FIELDS =
  'number,title,url,state,isDraft,headRefName,baseRefName,mergeable,reviewDecision,statusCheckRollup'

function isGhUnauthenticatedError(stderr: string): boolean {
  const lower = stderr.toLowerCase()
  return (
    lower.includes('gh auth login') ||
    lower.includes('not logged into any github hosts') ||
    lower.includes('authentication failed') ||
    lower.includes('to get started with github cli') ||
    lower.includes('bad credentials') ||
    lower.includes('http 401') ||
    lower.includes('token has expired') ||
    lower.includes('gh auth refresh') ||
    lower.includes('error authenticating') ||
    lower.includes('missing required scopes')
  )
}

function isNoPrFoundError(stderr: string): boolean {
  const lower = stderr.toLowerCase()
  return (
    lower.includes('no pull requests found') ||
    lower.includes('could not resolve to a pullrequest') ||
    lower.includes('not a pull request')
  )
}

export async function getPrStatus(input: {
  path?: string
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<PrStatusResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const accessRes = await resolveDirectoryAccess(input)
  if ('error' in accessRes) return accessRes
  const { realDir } = accessRes

  const repoRoot = await detectRepoRoot(realDir)
  if (!repoRoot) {
    return {
      isGitRepo: false,
      repoRoot: realDir,
      branch: null,
      ghAvailable: false,
      ghAuthenticated: false,
      pr: null,
    }
  }
  const branch = await detectBranch(repoRoot)

  const prRes = await run(
    'gh',
    repoRoot,
    ['pr', 'view', '--json', PR_VIEW_FIELDS],
    NETWORK_TIMEOUT_MS,
  )
  if (prRes.enoent) {
    return {
      isGitRepo: true,
      repoRoot,
      branch,
      ghAvailable: false,
      ghAuthenticated: false,
      ghNotice:
        'GitHub CLI (gh) is not installed. Install it from https://cli.github.com and run `gh auth login` to enable PR actions.',
      pr: null,
    }
  }
  if (prRes.timedOut) {
    return { status: 504, error: 'gh pr view timed out' }
  }
  if (prRes.exitCode !== 0) {
    const errText = prRes.stderr.trim()
    if (isGhUnauthenticatedError(errText)) {
      return {
        isGitRepo: true,
        repoRoot,
        branch,
        ghAvailable: true,
        ghAuthenticated: false,
        ghNotice:
          'GitHub CLI (gh) is not authenticated. Run `gh auth login` in your terminal to enable PR status, creation, and merging.',
        pr: null,
      }
    }
    if (isNoPrFoundError(errText)) {
      return {
        isGitRepo: true,
        repoRoot,
        branch,
        ghAvailable: true,
        ghAuthenticated: true,
        pr: null,
      }
    }
    return {
      isGitRepo: true,
      repoRoot,
      branch,
      ghAvailable: true,
      ghAuthenticated: true,
      ghNotice: errText || 'Unable to inspect pull request for current branch.',
      pr: null,
    }
  }

  const pr = parsePrJson(prRes.stdout)
  return {
    isGitRepo: true,
    repoRoot,
    branch,
    ghAvailable: true,
    ghAuthenticated: true,
    pr,
  }
}

export async function createPr(input: {
  path?: string
  title?: string
  body?: string
  baseRef?: string
  draft?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<PrCreateResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const title = input.title?.trim() ?? ''
  if (!title) {
    return { status: 400, error: 'PR title is required' }
  }
  if (input.baseRef !== undefined && input.baseRef.trim() && !isStrictBranchName(input.baseRef)) {
    return { status: 400, error: 'invalid baseRef' }
  }

  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  const args: string[] = ['pr', 'create', '--title', title, '--body', input.body ?? '']
  if (input.baseRef?.trim()) {
    args.push('--base', input.baseRef.trim())
  }
  if (input.draft === true) {
    args.push('--draft')
  }

  const createRes = await run('gh', ctx.repoRoot, args, NETWORK_TIMEOUT_MS)
  if (createRes.enoent) {
    return {
      status: 400,
      error: 'GitHub CLI (gh) is not installed. Install it and run `gh auth login`.',
    }
  }
  if (createRes.timedOut) return { status: 504, error: 'gh pr create timed out' }
  if (createRes.exitCode !== 0) {
    return { status: 400, error: createRes.stderr.trim() || 'gh pr create failed' }
  }

  const urlLine =
    createRes.stdout
      .trim()
      .split('\n')
      .map((l) => l.trim())
      .find((l) => l.startsWith('http://') || l.startsWith('https://')) ?? createRes.stdout.trim()

  const viewRes = await run(
    'gh',
    ctx.repoRoot,
    ['pr', 'view', '--json', PR_VIEW_FIELDS],
    NETWORK_TIMEOUT_MS,
  )
  const pr = viewRes.exitCode === 0 ? parsePrJson(viewRes.stdout) : null
  const numMatch = /\/pull\/(\d+)/.exec(urlLine)
  const number = pr?.number ?? (numMatch ? Number.parseInt(numMatch[1], 10) : undefined)

  return {
    ok: true,
    repoRoot: ctx.repoRoot,
    url: pr?.url ?? urlLine,
    ...(number !== undefined ? { number } : {}),
    pr,
  }
}

export async function mergePr(input: {
  path?: string
  prNumber?: number
  method?: string
  deleteBranch?: boolean
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  checkUnfinishedTodos?: (repoRoot: string) => { openCount: number; ticketId?: string } | null
  exec?: ExecCommandFn
}): Promise<PrMergeResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const method = input.method?.trim().toLowerCase() || 'squash'
  if (!VALID_MERGE_METHODS.has(method)) {
    return { status: 400, error: 'invalid merge method; expected merge, squash, or rebase' }
  }
  if (input.prNumber !== undefined && (!Number.isInteger(input.prNumber) || input.prNumber <= 0)) {
    return { status: 400, error: 'invalid prNumber' }
  }

  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  const unfinished = input.checkUnfinishedTodos?.(ctx.repoRoot)
  if (unfinished && unfinished.openCount > 0) {
    return {
      status: 409,
      code: 'UNFINISHED_TODOS',
      error: `Cannot merge pull request: ${unfinished.openCount} unfinished workspace todo${unfinished.openCount === 1 ? '' : 's'} remain`,
    }
  }

  const args: string[] = ['pr', 'merge']
  if (input.prNumber !== undefined) {
    args.push(String(input.prNumber))
  }
  args.push(`--${method}`)
  if (input.deleteBranch === true) {
    args.push('--delete-branch')
  }

  const mergeRes = await run('gh', ctx.repoRoot, args, NETWORK_TIMEOUT_MS)
  if (mergeRes.enoent) {
    return {
      status: 400,
      error: 'GitHub CLI (gh) is not installed. Install it and run `gh auth login`.',
    }
  }
  if (mergeRes.timedOut) return { status: 504, error: 'gh pr merge timed out' }
  if (mergeRes.exitCode !== 0) {
    return { status: 400, error: mergeRes.stderr.trim() || 'gh pr merge failed' }
  }
  return {
    ok: true,
    repoRoot: ctx.repoRoot,
    merged: true,
    message: mergeRes.stdout.trim() || mergeRes.stderr.trim() || 'Pull request merged',
  }
}

const MAX_REVIEW_THREAD_PAGES = 5
const MAX_GRAPHQL_ID_LENGTH = 256
const MAX_REVIEW_REPLY_LENGTH = 32_768
const PR_THREAD_OWNERSHIP_CACHE_TTL_MS = 10 * 60 * 1000
const PR_THREAD_OWNERSHIP_CACHE_MAX_ENTRIES = 2_000

interface PrThreadOwnershipCacheEntry {
  repoRoot: string
  hostname: string
  ownerRepo: string
  prNumber: number
  threadId: string
  expiresAt: number
}

const prThreadOwnershipCache = new Map<string, PrThreadOwnershipCacheEntry>()

function makePrThreadOwnershipCacheKey(
  repoRoot: string,
  hostname: string,
  threadId: string,
): string {
  return `${repoRoot}\0${hostname}\0${threadId}`
}

function recordPrThreadOwnership(entry: {
  repoRoot: string
  hostname: string
  ownerRepo: string
  prNumber: number
  threadId: string
}): void {
  const hostname = normalizeRemoteHostname(entry.hostname)
  const ownerRepo = entry.ownerRepo.trim().toLowerCase()
  const threadId = entry.threadId.trim()
  if (
    !entry.repoRoot ||
    !hostname ||
    !ownerRepo ||
    !threadId ||
    !Number.isInteger(entry.prNumber) ||
    entry.prNumber <= 0
  ) {
    return
  }
  const now = Date.now()
  const key = makePrThreadOwnershipCacheKey(entry.repoRoot, hostname, threadId)
  prThreadOwnershipCache.delete(key)
  prThreadOwnershipCache.set(key, {
    repoRoot: entry.repoRoot,
    hostname,
    ownerRepo,
    prNumber: entry.prNumber,
    threadId,
    expiresAt: now + PR_THREAD_OWNERSHIP_CACHE_TTL_MS,
  })
  if (prThreadOwnershipCache.size > PR_THREAD_OWNERSHIP_CACHE_MAX_ENTRIES) {
    for (const [existingKey, existing] of prThreadOwnershipCache) {
      if (now >= existing.expiresAt) {
        prThreadOwnershipCache.delete(existingKey)
      }
    }
    while (prThreadOwnershipCache.size > PR_THREAD_OWNERSHIP_CACHE_MAX_ENTRIES) {
      const oldestKey = prThreadOwnershipCache.keys().next().value
      if (oldestKey === undefined) break
      prThreadOwnershipCache.delete(oldestKey)
    }
  }
}

function hasCachedPrThreadOwnership(input: {
  repoRoot: string
  hostname: string
  ownerRepo: string
  threadId: string
  expectedPrNumber?: number
}): boolean {
  const hostname = normalizeRemoteHostname(input.hostname)
  const threadId = input.threadId.trim()
  if (!input.repoRoot || !hostname || !threadId) return false
  const key = makePrThreadOwnershipCacheKey(input.repoRoot, hostname, threadId)
  const cached = prThreadOwnershipCache.get(key)
  if (!cached) return false
  if (Date.now() >= cached.expiresAt) {
    prThreadOwnershipCache.delete(key)
    return false
  }
  if (
    cached.repoRoot !== input.repoRoot ||
    cached.hostname !== hostname ||
    cached.threadId !== threadId
  ) {
    return false
  }
  if (cached.ownerRepo !== input.ownerRepo.trim().toLowerCase()) {
    return false
  }
  if (input.expectedPrNumber !== undefined && cached.prNumber !== input.expectedPrNumber) {
    return false
  }
  return true
}

const PR_REVIEW_THREADS_QUERY = `query($owner: String!, $name: String!, $prNumber: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $prNumber) {
      number
      url
      reviewThreads(first: 50, after: $after) {
        pageInfo {
          hasNextPage
          endCursor
        }
        nodes {
          id
          path
          line
          originalLine
          diffSide
          isResolved
          isOutdated
          resolvedBy {
            login
          }
          comments(first: 50) {
            pageInfo {
              hasNextPage
            }
            nodes {
              id
              databaseId
              body
              url
              createdAt
              updatedAt
              authorAssociation
              author {
                __typename
                login
              }
            }
          }
        }
      }
    }
  }
}`

const ADD_PR_REVIEW_THREAD_REPLY_MUTATION = `mutation($threadId: ID!, $body: String!) {
  addPullRequestReviewThreadReply(input: { pullRequestReviewThreadId: $threadId, body: $body }) {
    comment {
      id
      databaseId
      body
      url
      createdAt
      updatedAt
      authorAssociation
      author {
        __typename
        login
      }
    }
  }
}`

const RESOLVE_PR_REVIEW_THREAD_MUTATION = `mutation($threadId: ID!) {
  resolveReviewThread(input: { threadId: $threadId }) {
    thread {
      id
      isResolved
    }
  }
}`

const UNRESOLVE_PR_REVIEW_THREAD_MUTATION = `mutation($threadId: ID!) {
  unresolveReviewThread(input: { threadId: $threadId }) {
    thread {
      id
      isResolved
    }
  }
}`

const PR_REVIEW_THREAD_OWNERSHIP_QUERY = `query($threadId: ID!) {
  node(id: $threadId) {
    ... on PullRequestReviewThread {
      id
      pullRequest {
        number
        url
        repository {
          nameWithOwner
        }
      }
    }
  }
}`

function normalizeRemoteHostname(rawHost: string): string {
  return rawHost
    .trim()
    .toLowerCase()
    .replace(/^[^@]+@/, '')
    .replace(/:\d+$/, '')
    .replace(/\.+$/, '')
}

function isGithubRemoteHost(rawHost: string): boolean {
  const host = normalizeRemoteHostname(rawHost)
  if (!host) return false
  if (host === 'github.com' || host.endsWith('.github.com')) {
    return true
  }
  const configuredGhHost = process.env.GH_HOST?.trim()
  if (configuredGhHost) {
    const normalizedGhHost = normalizeRemoteHostname(
      configuredGhHost.replace(/^https?:\/\//i, '').replace(/\/.*$/, ''),
    )
    if (normalizedGhHost && host === normalizedGhHost) {
      return true
    }
  }
  return false
}

interface ParsedRemoteOwnerRepo {
  hostname: string
  owner: string
  name: string
  ownerRepo: string
}

function parseGithubRemoteOwnerRepo(remoteUrl: string): ParsedRemoteOwnerRepo | null {
  const trimmed = remoteUrl.trim()
  if (!trimmed) return null
  const httpsMatch = /^https?:\/\/([^/]+)\/([^/]+)\/([^/]+?)(?:\.git)?\/?$/i.exec(trimmed)
  if (httpsMatch) {
    const hostname = normalizeRemoteHostname(httpsMatch[1])
    if (!hostname) return null
    const owner = httpsMatch[2]
    const name = httpsMatch[3]
    return { hostname, owner, name, ownerRepo: `${owner}/${name}` }
  }
  const sshMatch = /^(?:ssh:\/\/)?git@([^:/]+)(?::\d+)?[:/]([^/]+)\/([^/]+?)(?:\.git)?\/?$/i.exec(
    trimmed,
  )
  if (sshMatch) {
    const hostname = normalizeRemoteHostname(sshMatch[1])
    if (!hostname) return null
    const owner = sshMatch[2]
    const name = sshMatch[3]
    return { hostname, owner, name, ownerRepo: `${owner}/${name}` }
  }
  return null
}

async function resolveLocalOriginOwnerRepo(
  run: ExecCommandFn,
  repoRoot: string,
): Promise<ParsedRemoteOwnerRepo | null> {
  const remoteRes = await run('git', repoRoot, ['remote', 'get-url', 'origin'])
  if (remoteRes.exitCode !== 0) return null
  return parseGithubRemoteOwnerRepo(remoteRes.stdout)
}

async function hasNonOriginGhResolvedRemote(
  run: ExecCommandFn,
  repoRoot: string,
): Promise<boolean> {
  const res = await run('git', repoRoot, [
    'config',
    '--get-regexp',
    '^remote\\.[^.]+\\.gh-resolved$',
  ])
  if (res.exitCode !== 0 || !res.stdout.trim()) return false
  for (const rawLine of res.stdout.split(/\r?\n/)) {
    const line = rawLine.trim()
    if (!line) continue
    const match = /^remote\.([^.]+)\.gh-resolved\s+(.+)$/i.exec(line)
    if (!match) continue
    const remoteName = match[1]
    const resolvedVal = match[2].trim().toLowerCase()
    if (remoteName === 'origin') {
      if (resolvedVal && resolvedVal !== 'base') return true
    } else if (resolvedVal && resolvedVal !== 'other') {
      return true
    }
  }
  return false
}

async function verifyPrReviewThreadOwnership(
  run: ExecCommandFn,
  repoRoot: string,
  threadId: string,
  expectedPrNumber?: number,
): Promise<FsBrowseError | null> {
  const localOrigin = await resolveLocalOriginOwnerRepo(run, repoRoot)
  const expectedOwnerRepo = localOrigin?.ownerRepo ?? null
  if (!expectedOwnerRepo && expectedPrNumber === undefined) {
    return null
  }
  if (
    localOrigin &&
    hasCachedPrThreadOwnership({
      repoRoot,
      hostname: localOrigin.hostname,
      ownerRepo: localOrigin.ownerRepo,
      threadId,
      expectedPrNumber,
    })
  ) {
    return null
  }
  const checkRes = await run(
    'gh',
    repoRoot,
    [
      'api',
      'graphql',
      '-f',
      `query=${PR_REVIEW_THREAD_OWNERSHIP_QUERY}`,
      '-f',
      `threadId=${threadId}`,
    ],
    NETWORK_TIMEOUT_MS,
  )
  if (checkRes.enoent) {
    return {
      status: 400,
      error: 'GitHub CLI (gh) is not installed. Install it and run `gh auth login`.',
    }
  }
  if (checkRes.timedOut) return { status: 504, error: 'gh api graphql timed out' }
  if (checkRes.exitCode !== 0) {
    return classifyPrReviewMutationError(
      checkRes.stderr.trim() || checkRes.stdout.trim(),
      'Failed to verify PR review thread ownership',
    )
  }
  let parsed: {
    data?: {
      node?: {
        id?: string
        pullRequest?: {
          number?: number
          url?: string
          repository?: { nameWithOwner?: string } | null
        } | null
      } | null
    }
    errors?: unknown[]
  }
  try {
    parsed = JSON.parse(checkRes.stdout) as typeof parsed
  } catch {
    return { status: 502, error: 'Failed to parse GitHub GraphQL thread ownership response' }
  }
  const gqlError = extractGraphqlErrorMessage(parsed)
  if (gqlError) {
    return classifyPrReviewMutationError(gqlError, 'Failed to verify PR review thread ownership')
  }
  const pr = parsed.data?.node?.pullRequest
  const actualOwnerRepo = pr?.repository?.nameWithOwner?.trim() ?? ''
  const actualPrNumber = typeof pr?.number === 'number' ? pr.number : null
  const actualPrUrlMeta = typeof pr?.url === 'string' ? parsePrUrlOwnerRepo(pr.url) : null
  const actualHostname = actualPrUrlMeta?.hostname ?? localOrigin?.hostname ?? ''
  if (
    !pr ||
    (expectedOwnerRepo && actualOwnerRepo.toLowerCase() !== expectedOwnerRepo.toLowerCase()) ||
    (expectedPrNumber !== undefined && actualPrNumber !== expectedPrNumber)
  ) {
    return {
      status: 403,
      code: 'THREAD_REPO_MISMATCH',
      error: 'Review thread does not belong to the target repository or pull request',
    }
  }
  if (actualHostname && actualOwnerRepo && actualPrNumber !== null) {
    recordPrThreadOwnership({
      repoRoot,
      hostname: actualHostname,
      ownerRepo: actualOwnerRepo,
      prNumber: actualPrNumber,
      threadId,
    })
  }
  return null
}

function isValidGraphqlNodeId(value: string): boolean {
  const trimmed = value.trim()
  if (!trimmed || trimmed.length > MAX_GRAPHQL_ID_LENGTH || trimmed.startsWith('-')) return false
  return /^[A-Za-z0-9_=-]+$/.test(trimmed)
}

function parsePrUrlOwnerRepo(
  url: string,
): { hostname: string; owner: string; name: string; prNumber: number } | null {
  const match = /https?:\/\/([^/]+)\/([^/]+)\/([^/]+)\/pull\/(\d+)/i.exec(url.trim())
  if (!match) return null
  const hostname = normalizeRemoteHostname(match[1])
  if (!hostname) return null
  const prNumber = Number.parseInt(match[4], 10)
  if (!Number.isSafeInteger(prNumber) || prNumber <= 0) return null
  return { hostname, owner: match[2], name: match[3], prNumber }
}

function isGhInsufficientScopeError(message: string): boolean {
  const lower = message.toLowerCase()
  return (
    lower.includes('insufficient') ||
    lower.includes('forbidden') ||
    lower.includes('http 403') ||
    lower.includes('resource not accessible') ||
    lower.includes('missing required scopes') ||
    lower.includes('must have admin') ||
    lower.includes('must have write') ||
    lower.includes('not authorized')
  )
}

interface RawGraphqlAuthor {
  __typename?: string
  login?: string
}

interface RawGraphqlReviewComment {
  id?: string
  databaseId?: number
  body?: string
  url?: string
  createdAt?: string
  updatedAt?: string
  authorAssociation?: string
  author?: RawGraphqlAuthor | null
}

interface RawGraphqlReviewThread {
  id?: string
  path?: string
  line?: number | null
  originalLine?: number | null
  diffSide?: string
  isResolved?: boolean
  isOutdated?: boolean
  resolvedBy?: { login?: string } | null
  comments?: {
    pageInfo?: { hasNextPage?: boolean } | null
    nodes?: (RawGraphqlReviewComment | null)[] | null
  } | null
}

function normalizePrReviewComment(raw: RawGraphqlReviewComment | null): PrReviewComment | null {
  if (!raw || typeof raw.id !== 'string' || !raw.id.trim()) return null
  const login = (raw.author?.login ?? '').trim() || 'ghost'
  const typename = (raw.author?.__typename ?? '').trim()
  const lowerLogin = login.toLowerCase()
  const isBot =
    typename === 'Bot' ||
    lowerLogin.endsWith('[bot]') ||
    lowerLogin === 'github-actions' ||
    lowerLogin === 'dependabot'
  const url = typeof raw.url === 'string' && raw.url.trim() ? raw.url.trim() : undefined
  const assoc =
    typeof raw.authorAssociation === 'string' && raw.authorAssociation.trim()
      ? raw.authorAssociation.trim().toUpperCase()
      : undefined
  const updatedAt =
    typeof raw.updatedAt === 'string' && raw.updatedAt.trim() ? raw.updatedAt.trim() : undefined
  return {
    id: raw.id.trim(),
    ...(typeof raw.databaseId === 'number' ? { databaseId: raw.databaseId } : {}),
    author: login,
    ...(assoc ? { authorAssociation: assoc } : {}),
    isBot,
    body: typeof raw.body === 'string' ? raw.body : '',
    ...(url ? { url } : {}),
    createdAt: typeof raw.createdAt === 'string' ? raw.createdAt.trim() : '',
    ...(updatedAt ? { updatedAt } : {}),
  }
}

function normalizePrReviewThread(raw: RawGraphqlReviewThread | null): PrReviewThread | null {
  if (!raw || typeof raw.id !== 'string' || !raw.id.trim()) return null
  const rawNodes = Array.isArray(raw.comments?.nodes) ? raw.comments.nodes : []
  const comments: PrReviewComment[] = []
  for (const node of rawNodes) {
    const comment = normalizePrReviewComment(node)
    if (comment) comments.push(comment)
  }
  const line = typeof raw.line === 'number' && Number.isInteger(raw.line) ? raw.line : null
  const originalLine =
    typeof raw.originalLine === 'number' && Number.isInteger(raw.originalLine)
      ? raw.originalLine
      : null
  const diffSide =
    typeof raw.diffSide === 'string' && raw.diffSide.trim().toUpperCase() === 'LEFT'
      ? 'LEFT'
      : 'RIGHT'
  const resolvedBy =
    typeof raw.resolvedBy?.login === 'string' && raw.resolvedBy.login.trim()
      ? raw.resolvedBy.login.trim()
      : undefined
  const commentsTruncated = raw.comments?.pageInfo?.hasNextPage === true
  return {
    id: raw.id.trim(),
    path: typeof raw.path === 'string' ? raw.path.trim() : '',
    line,
    originalLine,
    diffSide,
    isResolved: raw.isResolved === true,
    isOutdated: raw.isOutdated === true,
    ...(resolvedBy ? { resolvedBy } : {}),
    ...(commentsTruncated ? { commentsTruncated: true } : {}),
    comments,
  }
}

function extractGraphqlErrorMessage(parsed: unknown): string | null {
  if (!parsed || typeof parsed !== 'object') return null
  const errors = (parsed as { errors?: unknown }).errors
  if (!Array.isArray(errors) || errors.length === 0) return null
  const messages = errors
    .map((err) =>
      err && typeof err === 'object' && typeof (err as { message?: unknown }).message === 'string'
        ? (err as { message: string }).message.trim()
        : '',
    )
    .filter(Boolean)
  if (messages.length === 0) return 'GitHub GraphQL request failed'
  return sanitizeGhNotice(messages.join('; '))
}

function classifyPrReviewMutationError(rawError: string, fallback: string): FsBrowseError {
  const cleaned = sanitizeGhNotice(rawError) || fallback
  if (isGhInsufficientScopeError(rawError)) {
    return {
      status: 403,
      code: 'GH_INSUFFICIENT_SCOPE',
      error: `GitHub token lacks required write permissions: ${cleaned}`,
    }
  }
  if (isGhUnauthenticatedError(rawError)) {
    return {
      status: 401,
      code: 'GH_UNAUTHENTICATED',
      error: 'GitHub CLI (gh) is not authenticated. Run `gh auth login` to perform PR actions.',
    }
  }
  return { status: 400, error: cleaned }
}

function isGraphqlPrOrRepoNotFoundError(message: string): boolean {
  const lower = message.toLowerCase()
  return (
    lower.includes('could not resolve to a pullrequest') ||
    lower.includes('could not resolve to a repository')
  )
}

async function resolvePrMetadataViaGhView(
  run: ExecCommandFn,
  repoRoot: string,
  branch: string | null,
  inputPrNumber?: number,
): Promise<
  | { ok: true; hostname: string; owner: string; name: string; prNumber: number; prUrl: string }
  | { ok: false; response: PrReviewThreadsResult | FsBrowseError }
> {
  const viewArgs = ['pr', 'view']
  if (inputPrNumber !== undefined) viewArgs.push(String(inputPrNumber))
  viewArgs.push('--json', 'number,url')

  const viewRes = await run('gh', repoRoot, viewArgs, NETWORK_TIMEOUT_MS)
  if (viewRes.enoent) {
    return {
      ok: false,
      response: {
        isGitRepo: true,
        repoRoot,
        branch,
        ghAvailable: false,
        ghAuthenticated: false,
        ghNotice:
          'GitHub CLI (gh) is not installed. Install it from https://cli.github.com and run `gh auth login` to inspect PR review threads.',
        prNumber: null,
        threads: [],
        unresolvedCount: 0,
        outdatedCount: 0,
        resolvedCount: 0,
      },
    }
  }
  if (viewRes.timedOut)
    return { ok: false, response: { status: 504, error: 'gh pr view timed out' } }
  if (viewRes.exitCode !== 0) {
    const errText = viewRes.stderr.trim()
    if (isGhUnauthenticatedError(errText)) {
      return {
        ok: false,
        response: {
          isGitRepo: true,
          repoRoot,
          branch,
          ghAvailable: true,
          ghAuthenticated: false,
          ghNotice:
            'GitHub CLI (gh) is not authenticated. Run `gh auth login` in your terminal to inspect PR review threads.',
          prNumber: null,
          threads: [],
          unresolvedCount: 0,
          outdatedCount: 0,
          resolvedCount: 0,
        },
      }
    }
    if (isNoPrFoundError(errText)) {
      return {
        ok: false,
        response: {
          isGitRepo: true,
          repoRoot,
          branch,
          ghAvailable: true,
          ghAuthenticated: true,
          prNumber: null,
          threads: [],
          unresolvedCount: 0,
          outdatedCount: 0,
          resolvedCount: 0,
        },
      }
    }
    return {
      ok: false,
      response: {
        isGitRepo: true,
        repoRoot,
        branch,
        ghAvailable: true,
        ghAuthenticated: true,
        ghNotice: sanitizeGhNotice(errText) || 'Unable to inspect pull request for current branch.',
        prNumber: null,
        threads: [],
        unresolvedCount: 0,
        outdatedCount: 0,
        resolvedCount: 0,
      },
    }
  }

  let parsedView: { number?: number; url?: string }
  try {
    parsedView = JSON.parse(viewRes.stdout) as { number?: number; url?: string }
  } catch {
    return {
      ok: false,
      response: {
        isGitRepo: true,
        repoRoot,
        branch,
        ghAvailable: true,
        ghAuthenticated: true,
        ghNotice: 'Failed to parse GitHub CLI pull request metadata.',
        prNumber: null,
        threads: [],
        unresolvedCount: 0,
        outdatedCount: 0,
        resolvedCount: 0,
      },
    }
  }
  const prUrl = typeof parsedView.url === 'string' ? parsedView.url.trim() : ''
  const parsedOwnerRepo = prUrl ? parsePrUrlOwnerRepo(prUrl) : null
  const prNumber = parsedOwnerRepo?.prNumber ?? parsedView.number ?? inputPrNumber ?? null
  if (!parsedOwnerRepo || !prNumber) {
    return {
      ok: false,
      response: {
        isGitRepo: true,
        repoRoot,
        branch,
        ghAvailable: true,
        ghAuthenticated: true,
        ghNotice: 'Unable to determine GitHub repository owner and pull request number.',
        prNumber,
        ...(prUrl ? { prUrl } : {}),
        threads: [],
        unresolvedCount: 0,
        outdatedCount: 0,
        resolvedCount: 0,
      },
    }
  }
  return {
    ok: true,
    hostname: parsedOwnerRepo.hostname,
    owner: parsedOwnerRepo.owner,
    name: parsedOwnerRepo.name,
    prNumber,
    prUrl,
  }
}

async function fetchPrReviewThreadsPages(
  run: ExecCommandFn,
  repoRoot: string,
  branch: string | null,
  target: {
    hostname: string
    owner: string
    name: string
    prNumber: number
    prUrl: string
    allowNullPrFallback: boolean
  },
): Promise<
  | { kind: 'fallback' }
  | { kind: 'error'; response: PrReviewThreadsResult | FsBrowseError }
  | {
      kind: 'ok'
      prNumber: number
      prUrl: string
      hostname: string
      ownerRepo: string
      threads: PrReviewThread[]
      threadsTruncated: boolean
    }
> {
  const threads: PrReviewThread[] = []
  let afterCursor: string | null = null
  let threadsTruncated = false
  let resolvedPrNumber = target.prNumber
  let resolvedPrUrl = target.prUrl

  for (let page = 0; page < MAX_REVIEW_THREAD_PAGES; page++) {
    const gqlArgs = [
      'api',
      'graphql',
      '-f',
      `query=${PR_REVIEW_THREADS_QUERY}`,
      '-f',
      `owner=${target.owner}`,
      '-f',
      `name=${target.name}`,
      '-F',
      `prNumber=${target.prNumber}`,
    ]
    if (afterCursor) {
      gqlArgs.push('-f', `after=${afterCursor}`)
    }
    const gqlRes = await run('gh', repoRoot, gqlArgs, NETWORK_TIMEOUT_MS)
    if (gqlRes.enoent) {
      return {
        kind: 'error',
        response: {
          isGitRepo: true,
          repoRoot,
          branch,
          ghAvailable: false,
          ghAuthenticated: false,
          ghNotice: resolvedPrUrl
            ? 'GitHub CLI (gh) is not installed.'
            : 'GitHub CLI (gh) is not installed. Install it from https://cli.github.com and run `gh auth login` to inspect PR review threads.',
          prNumber: resolvedPrUrl ? resolvedPrNumber : null,
          ...(resolvedPrUrl ? { prUrl: resolvedPrUrl } : {}),
          threads: [],
          unresolvedCount: 0,
          outdatedCount: 0,
          resolvedCount: 0,
        },
      }
    }
    if (gqlRes.timedOut) {
      return { kind: 'error', response: { status: 504, error: 'gh api graphql timed out' } }
    }
    if (gqlRes.exitCode !== 0) {
      const errText = gqlRes.stderr.trim()
      if (isGhUnauthenticatedError(errText)) {
        return {
          kind: 'error',
          response: {
            isGitRepo: true,
            repoRoot,
            branch,
            ghAvailable: true,
            ghAuthenticated: false,
            ghNotice: resolvedPrUrl
              ? 'GitHub CLI (gh) is not authenticated. Run `gh auth login` in your terminal.'
              : 'GitHub CLI (gh) is not authenticated. Run `gh auth login` in your terminal to inspect PR review threads.',
            prNumber: resolvedPrUrl ? resolvedPrNumber : null,
            ...(resolvedPrUrl ? { prUrl: resolvedPrUrl } : {}),
            threads: [],
            unresolvedCount: 0,
            outdatedCount: 0,
            resolvedCount: 0,
          },
        }
      }
      if (target.allowNullPrFallback && page === 0 && isGraphqlPrOrRepoNotFoundError(errText)) {
        return { kind: 'fallback' }
      }
      return {
        kind: 'error',
        response: {
          isGitRepo: true,
          repoRoot,
          branch,
          ghAvailable: true,
          ghAuthenticated: true,
          ghNotice: sanitizeGhNotice(errText) || 'Failed to load PR review threads.',
          prNumber: resolvedPrNumber,
          ...(resolvedPrUrl ? { prUrl: resolvedPrUrl } : {}),
          threads: [],
          unresolvedCount: 0,
          outdatedCount: 0,
          resolvedCount: 0,
        },
      }
    }

    let gqlJson: {
      data?: {
        repository?: {
          pullRequest?: {
            number?: number
            url?: string
            reviewThreads?: {
              pageInfo?: { hasNextPage?: boolean; endCursor?: string | null }
              nodes?: (RawGraphqlReviewThread | null)[] | null
            }
          } | null
        } | null
      }
      errors?: unknown[]
    }
    try {
      gqlJson = JSON.parse(gqlRes.stdout) as typeof gqlJson
    } catch {
      return {
        kind: 'error',
        response: {
          isGitRepo: true,
          repoRoot,
          branch,
          ghAvailable: true,
          ghAuthenticated: true,
          ghNotice: 'Failed to parse GitHub GraphQL review threads response.',
          prNumber: resolvedPrNumber,
          ...(resolvedPrUrl ? { prUrl: resolvedPrUrl } : {}),
          threads: [],
          unresolvedCount: 0,
          outdatedCount: 0,
          resolvedCount: 0,
        },
      }
    }

    const pullRequest = gqlJson.data?.repository?.pullRequest ?? null
    const gqlError = extractGraphqlErrorMessage(gqlJson)
    if (
      target.allowNullPrFallback &&
      page === 0 &&
      !pullRequest &&
      (!gqlError || isGraphqlPrOrRepoNotFoundError(gqlError))
    ) {
      return { kind: 'fallback' }
    }
    if (gqlError) {
      return {
        kind: 'error',
        response: {
          isGitRepo: true,
          repoRoot,
          branch,
          ghAvailable: true,
          ghAuthenticated: true,
          ghNotice: gqlError,
          prNumber: resolvedPrNumber,
          ...(resolvedPrUrl ? { prUrl: resolvedPrUrl } : {}),
          threads: [],
          unresolvedCount: 0,
          outdatedCount: 0,
          resolvedCount: 0,
        },
      }
    }

    if (typeof pullRequest?.url === 'string' && pullRequest.url.trim()) {
      resolvedPrUrl = pullRequest.url.trim()
    }
    if (
      typeof pullRequest?.number === 'number' &&
      Number.isInteger(pullRequest.number) &&
      pullRequest.number > 0
    ) {
      resolvedPrNumber = pullRequest.number
    }

    const reviewThreads = pullRequest?.reviewThreads
    const rawNodes = Array.isArray(reviewThreads?.nodes) ? reviewThreads.nodes : []
    for (const node of rawNodes) {
      const normalized = normalizePrReviewThread(node)
      if (normalized) threads.push(normalized)
    }

    const hasNext = reviewThreads?.pageInfo?.hasNextPage === true
    const endCursor =
      typeof reviewThreads?.pageInfo?.endCursor === 'string' &&
      reviewThreads.pageInfo.endCursor.trim()
        ? reviewThreads.pageInfo.endCursor.trim()
        : null
    if (!hasNext || !endCursor) break
    if (page === MAX_REVIEW_THREAD_PAGES - 1) {
      threadsTruncated = true
      break
    }
    afterCursor = endCursor
  }

  const parsedUrlMeta = resolvedPrUrl ? parsePrUrlOwnerRepo(resolvedPrUrl) : null
  const hostname = parsedUrlMeta?.hostname ?? target.hostname
  const ownerRepo = parsedUrlMeta
    ? `${parsedUrlMeta.owner}/${parsedUrlMeta.name}`
    : `${target.owner}/${target.name}`

  return {
    kind: 'ok',
    prNumber: resolvedPrNumber,
    prUrl: resolvedPrUrl,
    hostname,
    ownerRepo,
    threads,
    threadsTruncated,
  }
}

export async function listPrReviewThreads(input: {
  path?: string
  prNumber?: number
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<PrReviewThreadsResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  if (input.prNumber !== undefined && (!Number.isInteger(input.prNumber) || input.prNumber <= 0)) {
    return { status: 400, error: 'invalid prNumber' }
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
      ghAvailable: false,
      ghAuthenticated: false,
      prNumber: null,
      threads: [],
      unresolvedCount: 0,
      outdatedCount: 0,
      resolvedCount: 0,
    }
  }
  if (!allowHostPaths && (!owning || !isPathInside(repoRoot, owning.dir))) {
    return { status: 403, error: CUSTOM_PATH_FORBIDDEN, code: 'CUSTOM_PATH_FORBIDDEN' }
  }
  const branch = await detectBranch(repoRoot)

  let pageResult: {
    kind: 'ok'
    prNumber: number
    prUrl: string
    hostname: string
    ownerRepo: string
    threads: PrReviewThread[]
    threadsTruncated: boolean
  } | null = null

  if (input.prNumber !== undefined) {
    const localOrigin = await resolveLocalOriginOwnerRepo(run, repoRoot)
    if (
      localOrigin &&
      isGithubRemoteHost(localOrigin.hostname) &&
      !(await hasNonOriginGhResolvedRemote(run, repoRoot))
    ) {
      const directRes = await fetchPrReviewThreadsPages(run, repoRoot, branch, {
        hostname: localOrigin.hostname,
        owner: localOrigin.owner,
        name: localOrigin.name,
        prNumber: input.prNumber,
        prUrl: '',
        allowNullPrFallback: true,
      })
      if (directRes.kind === 'error') return directRes.response
      if (directRes.kind === 'ok') pageResult = directRes
    }
  }

  if (!pageResult) {
    const viewMeta = await resolvePrMetadataViaGhView(run, repoRoot, branch, input.prNumber)
    if (!viewMeta.ok) return viewMeta.response
    const fallbackRes = await fetchPrReviewThreadsPages(run, repoRoot, branch, {
      hostname: viewMeta.hostname,
      owner: viewMeta.owner,
      name: viewMeta.name,
      prNumber: viewMeta.prNumber,
      prUrl: viewMeta.prUrl,
      allowNullPrFallback: false,
    })
    if (fallbackRes.kind === 'error') return fallbackRes.response
    if (fallbackRes.kind === 'fallback') {
      return {
        isGitRepo: true,
        repoRoot,
        branch,
        ghAvailable: true,
        ghAuthenticated: true,
        prNumber: viewMeta.prNumber,
        ...(viewMeta.prUrl ? { prUrl: viewMeta.prUrl } : {}),
        threads: [],
        unresolvedCount: 0,
        outdatedCount: 0,
        resolvedCount: 0,
      }
    }
    pageResult = fallbackRes
  }

  const { prNumber, prUrl, hostname, ownerRepo, threads, threadsTruncated } = pageResult
  for (const thread of threads) {
    recordPrThreadOwnership({
      repoRoot,
      hostname,
      ownerRepo,
      prNumber,
      threadId: thread.id,
    })
  }

  let unresolvedCount = 0
  let outdatedCount = 0
  let resolvedCount = 0
  let anyCommentsTruncated = false
  for (const thread of threads) {
    if (thread.commentsTruncated) anyCommentsTruncated = true
    if (thread.isResolved) {
      resolvedCount++
    } else if (thread.isOutdated) {
      outdatedCount++
    } else {
      unresolvedCount++
    }
  }
  const truncated = threadsTruncated || anyCommentsTruncated

  return {
    isGitRepo: true,
    repoRoot,
    branch,
    ghAvailable: true,
    ghAuthenticated: true,
    prNumber,
    ...(prUrl ? { prUrl } : {}),
    ...(truncated ? { truncated: true } : {}),
    threads,
    unresolvedCount,
    outdatedCount,
    resolvedCount,
  }
}

export async function replyToPrReviewThread(input: {
  path?: string
  threadId?: string
  body?: string
  prNumber?: number
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<PrReviewReplyResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const threadId = input.threadId?.trim() ?? ''
  if (!isValidGraphqlNodeId(threadId)) {
    return { status: 400, error: 'valid threadId is required' }
  }
  if (input.prNumber !== undefined && (!Number.isInteger(input.prNumber) || input.prNumber <= 0)) {
    return { status: 400, error: 'invalid prNumber' }
  }
  const body = input.body?.trim() ?? ''
  if (!body) {
    return { status: 400, error: 'reply body is required' }
  }
  if (body.length > MAX_REVIEW_REPLY_LENGTH) {
    return { status: 400, error: 'reply body exceeds maximum length' }
  }

  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  const ownershipErr = await verifyPrReviewThreadOwnership(
    run,
    ctx.repoRoot,
    threadId,
    input.prNumber,
  )
  if (ownershipErr) return ownershipErr

  const res = await run(
    'gh',
    ctx.repoRoot,
    [
      'api',
      'graphql',
      '-f',
      `query=${ADD_PR_REVIEW_THREAD_REPLY_MUTATION}`,
      '-f',
      `threadId=${threadId}`,
      '-f',
      `body=${body}`,
    ],
    NETWORK_TIMEOUT_MS,
  )
  if (res.enoent) {
    return {
      status: 400,
      error: 'GitHub CLI (gh) is not installed. Install it and run `gh auth login`.',
    }
  }
  if (res.timedOut) return { status: 504, error: 'gh api graphql timed out' }
  if (res.exitCode !== 0) {
    return classifyPrReviewMutationError(
      res.stderr.trim() || res.stdout.trim(),
      'Failed to post PR review reply',
    )
  }

  let parsed: {
    data?: {
      addPullRequestReviewThreadReply?: { comment?: RawGraphqlReviewComment | null } | null
    }
    errors?: unknown[]
  }
  try {
    parsed = JSON.parse(res.stdout) as typeof parsed
  } catch {
    return { status: 502, error: 'Failed to parse GitHub GraphQL reply response' }
  }
  const gqlError = extractGraphqlErrorMessage(parsed)
  if (gqlError) {
    return classifyPrReviewMutationError(gqlError, 'Failed to post PR review reply')
  }
  const comment = normalizePrReviewComment(
    parsed.data?.addPullRequestReviewThreadReply?.comment ?? null,
  )
  if (!comment) {
    return { status: 502, error: 'GitHub GraphQL reply response omitted created comment' }
  }
  return {
    ok: true,
    repoRoot: ctx.repoRoot,
    threadId,
    comment,
  }
}

export async function setPrReviewThreadResolved(input: {
  path?: string
  threadId?: string
  resolved?: boolean
  prNumber?: number
  projects?: ProjectConfig[]
  allowHostPaths?: boolean
  exec?: ExecCommandFn
}): Promise<PrReviewResolveResult | FsBrowseError> {
  const run = input.exec ?? defaultExecCommand
  const threadId = input.threadId?.trim() ?? ''
  if (!isValidGraphqlNodeId(threadId)) {
    return { status: 400, error: 'valid threadId is required' }
  }
  if (input.prNumber !== undefined && (!Number.isInteger(input.prNumber) || input.prNumber <= 0)) {
    return { status: 400, error: 'invalid prNumber' }
  }
  if (typeof input.resolved !== 'boolean') {
    return { status: 400, error: 'resolved must be a boolean' }
  }

  const ctx = await resolveRepoContext(input)
  if ('error' in ctx) return ctx

  const ownershipErr = await verifyPrReviewThreadOwnership(
    run,
    ctx.repoRoot,
    threadId,
    input.prNumber,
  )
  if (ownershipErr) return ownershipErr

  const mutation = input.resolved
    ? RESOLVE_PR_REVIEW_THREAD_MUTATION
    : UNRESOLVE_PR_REVIEW_THREAD_MUTATION
  const res = await run(
    'gh',
    ctx.repoRoot,
    ['api', 'graphql', '-f', `query=${mutation}`, '-f', `threadId=${threadId}`],
    NETWORK_TIMEOUT_MS,
  )
  if (res.enoent) {
    return {
      status: 400,
      error: 'GitHub CLI (gh) is not installed. Install it and run `gh auth login`.',
    }
  }
  if (res.timedOut) return { status: 504, error: 'gh api graphql timed out' }
  if (res.exitCode !== 0) {
    return classifyPrReviewMutationError(
      res.stderr.trim() || res.stdout.trim(),
      input.resolved ? 'Failed to resolve review thread' : 'Failed to unresolve review thread',
    )
  }

  let parsed: {
    data?: {
      resolveReviewThread?: { thread?: { id?: string; isResolved?: boolean } | null } | null
      unresolveReviewThread?: { thread?: { id?: string; isResolved?: boolean } | null } | null
    }
    errors?: unknown[]
  }
  try {
    parsed = JSON.parse(res.stdout) as typeof parsed
  } catch {
    return { status: 502, error: 'Failed to parse GitHub GraphQL resolve response' }
  }
  const gqlError = extractGraphqlErrorMessage(parsed)
  if (gqlError) {
    return classifyPrReviewMutationError(
      gqlError,
      input.resolved ? 'Failed to resolve review thread' : 'Failed to unresolve review thread',
    )
  }
  const threadObj = input.resolved
    ? parsed.data?.resolveReviewThread?.thread
    : parsed.data?.unresolveReviewThread?.thread
  if (!threadObj || typeof threadObj.id !== 'string') {
    return { status: 502, error: 'GitHub GraphQL resolve response omitted updated thread' }
  }
  return {
    ok: true,
    repoRoot: ctx.repoRoot,
    threadId: threadObj.id.trim() || threadId,
    isResolved: threadObj.isResolved === true,
  }
}

const GH_API_USER_REPOS_PATH =
  'user/repos?affiliation=owner,collaborator,organization_member&sort=updated&per_page=100'
const GH_API_PER_PAGE = 100
const DEFAULT_GH_REPO_LIMIT = 30
const MAX_GH_REPO_LIMIT = 100
const MAX_GH_QUERY_LENGTH = 200
const MAX_GH_NOTICE_LENGTH = 240

function sanitizeGhNotice(raw: string, maxLen = MAX_GH_NOTICE_LENGTH): string {
  const redacted = raw
    .replace(/\bgh[pousr]_[A-Za-z0-9_]+\b/g, '[REDACTED]')
    .replace(/\bgithub_pat_[A-Za-z0-9_]+\b/g, '[REDACTED]')
    .replace(/\bBearer\s+\S+/gi, 'Bearer [REDACTED]')
    .replace(/([a-zA-Z][a-zA-Z0-9+.-]*:\/\/)([^/\s:@]+):([^/\s@]+)@/g, '$1[REDACTED]@')
    .replace(/[\r\n\t]+/g, ' ')
    .replace(/\s{2,}/g, ' ')
    .trim()
  if (redacted.length <= maxLen) return redacted
  return `${redacted.slice(0, maxLen - 1).trimEnd()}…`
}

function sanitizeGithubQuery(raw: unknown, maxLen = MAX_GH_QUERY_LENGTH): string {
  if (typeof raw !== 'string') return ''
  let cleaned = ''
  for (let i = 0; i < raw.length; i++) {
    const code = raw.charCodeAt(i)
    if (code >= 0x20 && code !== 0x7f) {
      cleaned += raw[i]
    }
  }
  return cleaned.trim().slice(0, maxLen)
}

function toGithubCloneUrl(rawUrl: string, rawCloneUrl?: string): string {
  const candidate = (rawCloneUrl ?? '').trim() || rawUrl.trim()
  if (!candidate || candidate.startsWith('-')) return ''
  const trimmed = candidate.replace(/\/+$/, '')
  if (trimmed.endsWith('.git')) return trimmed
  return `${trimmed}.git`
}

function sanitizeSshUrl(rawSshUrl: unknown): string | undefined {
  if (typeof rawSshUrl !== 'string') return undefined
  const trimmed = rawSshUrl.trim()
  if (!trimmed || trimmed.startsWith('-')) return undefined
  return trimmed
}

function normalizeVisibility(rawVisibility: unknown, rawIsPrivate: unknown): string {
  if (typeof rawVisibility === 'string' && rawVisibility.trim()) {
    const normalized = rawVisibility.trim().toLowerCase()
    if (normalized === 'private' || normalized === 'public' || normalized === 'internal') {
      return normalized
    }
  }
  return rawIsPrivate === true ? 'private' : 'public'
}

function parseGithubReposJson(stdout: string): GithubRepoItem[] | null {
  let raw: unknown
  try {
    raw = JSON.parse(stdout)
  } catch {
    return null
  }
  if (!Array.isArray(raw)) return null
  const repos: GithubRepoItem[] = []
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue
    const obj = item as Record<string, unknown>
    const nameWithOwner =
      typeof obj.nameWithOwner === 'string' && obj.nameWithOwner.trim()
        ? obj.nameWithOwner.trim()
        : typeof obj.full_name === 'string'
          ? obj.full_name.trim()
          : ''
    const url =
      typeof obj.html_url === 'string' && obj.html_url.trim()
        ? obj.html_url.trim()
        : typeof obj.url === 'string'
          ? obj.url.trim()
          : ''
    const rawCloneUrl =
      typeof obj.cloneUrl === 'string'
        ? obj.cloneUrl
        : typeof obj.clone_url === 'string'
          ? obj.clone_url
          : undefined
    const cloneUrl = toGithubCloneUrl(url, rawCloneUrl)
    if (!nameWithOwner || !cloneUrl) continue
    const sshUrl = sanitizeSshUrl(obj.sshUrl ?? obj.ssh_url)
    const fallbackName = nameWithOwner.includes('/')
      ? nameWithOwner.slice(nameWithOwner.lastIndexOf('/') + 1)
      : nameWithOwner
    const name = typeof obj.name === 'string' && obj.name.trim() ? obj.name.trim() : fallbackName
    const defaultBranchRef = obj.defaultBranchRef as Record<string, unknown> | null | undefined
    const rawBranch =
      typeof defaultBranchRef?.name === 'string'
        ? defaultBranchRef.name.trim()
        : typeof obj.defaultBranch === 'string'
          ? obj.defaultBranch.trim()
          : typeof obj.default_branch === 'string'
            ? obj.default_branch.trim()
            : ''
    const defaultBranch = rawBranch && !rawBranch.startsWith('-') ? rawBranch : null
    const rawUpdatedAt =
      typeof obj.updatedAt === 'string'
        ? obj.updatedAt
        : typeof obj.updated_at === 'string'
          ? obj.updated_at
          : ''
    const updatedAt = rawUpdatedAt.trim() ? rawUpdatedAt.trim() : null
    const description =
      typeof obj.description === 'string' && obj.description.trim()
        ? obj.description.trim()
        : undefined
    repos.push({
      nameWithOwner,
      name,
      cloneUrl,
      ...(sshUrl ? { sshUrl } : {}),
      url: url || cloneUrl.replace(/\.git$/, ''),
      defaultBranch,
      visibility: normalizeVisibility(obj.visibility, obj.isPrivate ?? obj.private),
      updatedAt,
      ...(description ? { description } : {}),
    })
  }
  return repos
}

export async function listGithubRepos(input?: {
  query?: string
  limit?: number
  cwd?: string
  exec?: ExecCommandFn
}): Promise<GithubReposResult | FsBrowseError> {
  const run = input?.exec ?? defaultExecCommand
  const query = sanitizeGithubQuery(input?.query)
  let limit = DEFAULT_GH_REPO_LIMIT
  if (input?.limit !== undefined) {
    if (typeof input.limit !== 'number' || !Number.isSafeInteger(input.limit) || input.limit < 1) {
      return { status: 400, error: 'limit must be a positive integer' }
    }
    limit = Math.min(input.limit, MAX_GH_REPO_LIMIT)
  }

  const cwd = input?.cwd ?? process.cwd()

  const res = await run('gh', cwd, ['api', GH_API_USER_REPOS_PATH], NETWORK_TIMEOUT_MS)

  if (res.enoent) {
    return {
      ghAvailable: false,
      ghAuthenticated: false,
      ghNotice:
        'GitHub CLI (gh) is not installed. Install it from https://cli.github.com and run `gh auth login` to browse GitHub repositories.',
      truncated: false,
      repos: [],
    }
  }
  if (res.timedOut) {
    return { status: 504, error: 'gh api user/repos timed out' }
  }
  if (res.exitCode !== 0) {
    const errText = res.stderr.trim()
    if (isGhUnauthenticatedError(errText)) {
      return {
        ghAvailable: true,
        ghAuthenticated: false,
        ghNotice:
          'GitHub CLI (gh) is not authenticated. Run `gh auth login` in your terminal to browse your GitHub repositories.',
        truncated: false,
        repos: [],
      }
    }
    return {
      ghAvailable: true,
      ghAuthenticated: true,
      ghNotice: sanitizeGhNotice(errText) || 'Unable to list GitHub repositories.',
      truncated: false,
      repos: [],
    }
  }

  const parsed = parseGithubReposJson(res.stdout)
  if (!parsed) {
    return {
      ghAvailable: true,
      ghAuthenticated: true,
      ghNotice: 'Failed to parse GitHub CLI repository list output.',
      truncated: false,
      repos: [],
    }
  }

  const needle = query.toLowerCase()
  const filtered = needle
    ? parsed.filter(
        (repo) =>
          repo.nameWithOwner.toLowerCase().includes(needle) ||
          repo.name.toLowerCase().includes(needle) ||
          (repo.description?.toLowerCase().includes(needle) ?? false),
      )
    : parsed

  const truncated = parsed.length >= GH_API_PER_PAGE || filtered.length > limit

  return {
    ghAvailable: true,
    ghAuthenticated: true,
    truncated,
    repos: filtered.slice(0, limit),
  }
}
