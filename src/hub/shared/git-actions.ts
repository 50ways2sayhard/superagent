// Guarded git write actions and `gh` CLI pull request helpers for Hub workspace routes.
import { execFile } from 'node:child_process'
import { lstat, unlink } from 'node:fs/promises'
import { dirname, relative, resolve } from 'node:path'
import type { ProjectConfig } from '../../config/defaults.ts'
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
  SAFE_GIT_CONFIG_ARGS,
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
const SAFE_GIT_HOOK_PRESERVING_ARGS = [
  '-c',
  'core.fsmonitor=false',
  '-c',
  'protocol.ext.allow=never',
] as const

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
