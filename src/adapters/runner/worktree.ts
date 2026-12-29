// Runner-managed git worktrees: per-ticket isolation for local and remote git repositories,
// shared bare mirrors for remote URLs, .worktreeinclude copying, per-repo locking, and cleanup.
import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  realpathSync,
  renameSync,
  rmSync,
  statSync,
} from 'node:fs'
import { dirname, isAbsolute, join, relative, resolve } from 'node:path'
import { promisify } from 'node:util'
import type { ProjectWorkspace } from '../../protocol/assignment.ts'
import { cleanEnv } from './agents/cli-agent.ts'
import { expandHome } from './runtime.ts'

const execFileAsync = promisify(execFile)

// In-process per-repository mutex keyed by canonical repository path.
const repoLocks = new Map<string, Promise<void>>()

export async function withRepoLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  const prev = repoLocks.get(key) ?? Promise.resolve()
  let release!: () => void
  const next = new Promise<void>((r) => {
    release = r
  })
  const tail = prev.then(() => next)
  repoLocks.set(key, tail)
  await prev
  try {
    return await fn()
  } finally {
    release()
    if (repoLocks.get(key) === tail) repoLocks.delete(key)
  }
}

function safeRealpath(p: string): string {
  try {
    return realpathSync(p)
  } catch {
    return resolve(p)
  }
}

function isInsideRoot(candidate: string, root: string): boolean {
  const rel = relative(root, candidate)
  return rel === '' || (!rel.startsWith('..') && !isAbsolute(rel))
}

export function sanitizePathSegment(raw: string): string {
  const cleaned = raw
    .trim()
    .replace(/[/\\]+/g, '-')
    .replace(/\.\.+/g, '-')
    .replace(/[^a-zA-Z0-9._-]+/g, '-')
    .replace(/^-+|-+$/g, '')
  return cleaned || 'default'
}

export function worktreeBranchName(shortName: string): string {
  const cleaned = shortName
    .trim()
    .replace(/[\s~^:?*[\]\\]+/g, '-')
    .replace(/\.{2,}/g, '-')
    .replace(/\/+/g, '-')
    .replace(/^-+|-+$/g, '')
    .replace(/\.lock$/i, '-lock')
  return `superagent/${cleaned || 'ticket'}`
}

export function worktreeDirFor(workRoot: string, projectName: string, shortName: string): string {
  return join(
    workRoot,
    'worktrees',
    sanitizePathSegment(projectName),
    sanitizePathSegment(shortName),
  )
}

export function bareMirrorDirFor(workRoot: string, gitUrl: string): string {
  const hash = createHash('sha256').update(gitUrl).digest('hex').slice(0, 12)
  const trimmed = gitUrl
    .trim()
    .replace(/\/+$/, '')
    .replace(/\.git$/i, '')
  const lastSep = Math.max(trimmed.lastIndexOf('/'), trimmed.lastIndexOf(':'))
  const slug = sanitizePathSegment(lastSep >= 0 ? trimmed.slice(lastSep + 1) : trimmed)
  return join(workRoot, 'repos', `${slug}-${hash}.git`)
}

async function runGit(args: string[], cwd?: string): Promise<string> {
  const { stdout } = await execFileAsync('git', args, {
    ...(cwd ? { cwd } : {}),
    env: { ...cleanEnv(), GIT_TERMINAL_PROMPT: '0' },
  })
  return stdout
}

async function gitSucceeds(args: string[], cwd?: string): Promise<boolean> {
  try {
    await runGit(args, cwd)
    return true
  } catch {
    return false
  }
}

export async function detectGitRoot(dir: string): Promise<string | null> {
  try {
    const out = (await runGit(['-C', dir, 'rev-parse', '--show-toplevel'])).trim()
    return out ? safeRealpath(out) : null
  } catch {
    return null
  }
}

function isGitWorktreeDir(dir: string): boolean {
  return existsSync(dir) && existsSync(join(dir, '.git'))
}

function prepareEmptyTargetDir(dir: string): void {
  if (!existsSync(dir)) return
  if (statSync(dir).isDirectory() && readdirSync(dir).length === 0) {
    rmSync(dir, { recursive: true, force: true })
  } else {
    renameSync(dir, `${dir}.preworktree-${Date.now()}`)
  }
}

interface IncludeRule {
  negated: boolean
  dirOnly: boolean
  regex: RegExp
}

function globToRegex(pattern: string): string {
  let out = ''
  let i = 0
  while (i < pattern.length) {
    const ch = pattern[i]
    if (ch === '*') {
      if (pattern[i + 1] === '*') {
        if (pattern[i + 2] === '/') {
          out += '(?:.*/)?'
          i += 3
          continue
        }
        out += '.*'
        i += 2
        continue
      }
      out += '[^/]*'
      i++
      continue
    }
    if (ch === '?') {
      out += '[^/]'
      i++
      continue
    }
    out += ch.replace(/[.+^${}()|[\]\\]/g, '\\$&')
    i++
  }
  return out
}

function parseWorktreeIncludeRules(content: string): {
  rules: IncludeRule[]
  mentionsNodeModules: boolean
} {
  const rules: IncludeRule[] = []
  let mentionsNodeModules = false
  for (const rawLine of content.split('\n')) {
    const line = rawLine.replace(/\r$/, '').trim()
    if (!line || line.startsWith('#')) continue
    if (line.includes('node_modules')) mentionsNodeModules = true
    let pattern = line
    let negated = false
    if (pattern.startsWith('!')) {
      negated = true
      pattern = pattern.slice(1)
    }
    if (!pattern) continue
    let dirOnly = false
    if (pattern.endsWith('/')) {
      dirOnly = true
      pattern = pattern.replace(/\/+$/, '')
    }
    if (!pattern) continue
    const anchored = pattern.startsWith('/')
    if (anchored) pattern = pattern.slice(1)
    const hasSlash = pattern.includes('/')
    const body = globToRegex(pattern)
    const prefix = anchored || hasSlash ? '^' : '(?:^|/)'
    const suffix = dirOnly ? '(?:/.*)?$' : '(?:/.*)?$'
    rules.push({
      negated,
      dirOnly,
      regex: new RegExp(`${prefix}${body}${suffix}`),
    })
  }
  return { rules, mentionsNodeModules }
}

function matchesIncludeRules(relPosix: string, isDir: boolean, rules: IncludeRule[]): boolean {
  let matched = false
  for (const rule of rules) {
    if (rule.dirOnly && !isDir) {
      // A dirOnly rule like `secrets/` matches files inside `secrets/...`, which `(?:/.*)?$` covers
      // as long as we check the path has a slash or is a directory.
      if (!rule.regex.test(relPosix) || !relPosix.includes('/')) continue
      matched = !rule.negated
      continue
    }
    if (rule.regex.test(relPosix)) {
      matched = !rule.negated
    }
  }
  return matched
}

export function copyWorktreeIncludes(sourceRoot: string, worktreeDir: string): string[] {
  const includeFile = join(sourceRoot, '.worktreeinclude')
  if (!existsSync(includeFile)) return []
  try {
    if (!statSync(includeFile).isFile()) return []
  } catch {
    return []
  }
  const { rules, mentionsNodeModules } = parseWorktreeIncludeRules(
    readFileSync(includeFile, 'utf8'),
  )
  if (rules.length === 0) return []

  const canonicalSource = safeRealpath(sourceRoot)
  const copied: string[] = []

  const walk = (absDir: string, relDir: string) => {
    let entries
    try {
      entries = readdirSync(absDir, { withFileTypes: true })
    } catch {
      return
    }
    for (const entry of entries) {
      if (entry.name === '.git') continue
      if (entry.name === 'node_modules' && !mentionsNodeModules) continue
      const absPath = join(absDir, entry.name)
      const relPosix = relDir ? `${relDir}/${entry.name}` : entry.name
      let st
      try {
        st = lstatSync(absPath)
      } catch {
        continue
      }
      if (st.isSymbolicLink()) {
        const real = safeRealpath(absPath)
        if (!isInsideRoot(real, canonicalSource)) continue
        try {
          st = statSync(real)
        } catch {
          continue
        }
      }
      if (st.isDirectory()) {
        walk(absPath, relPosix)
      } else if (st.isFile()) {
        if (!matchesIncludeRules(relPosix, false, rules)) continue
        const dest = join(worktreeDir, relPosix)
        if (existsSync(dest)) continue
        mkdirSync(dirname(dest), { recursive: true })
        copyFileSync(absPath, dest)
        copied.push(relPosix)
      }
    }
  }

  walk(canonicalSource, '')
  return copied
}

export interface PreparedWorkspace {
  dir: string
  created: boolean
  isolated: boolean
  warnings: string[]
}

export async function prepareLocalWorkspace(opts: {
  workRoot: string
  shortName: string
  workspace: Extract<ProjectWorkspace, { kind: 'local' }>
}): Promise<PreparedWorkspace> {
  const { workRoot, shortName, workspace: ws } = opts
  const dir = expandHome(ws.path)
  if (!existsSync(dir)) {
    throw new Error(`project ${ws.name}: local directory not found: ${dir}`)
  }
  if (!statSync(dir).isDirectory()) {
    throw new Error(`project ${ws.name}: local path is not a directory: ${dir}`)
  }
  if (ws.baseBranch?.startsWith('-')) {
    throw new Error(`project ${ws.name}: invalid baseBranch`)
  }
  if (ws.isolation === 'direct') {
    return { dir, created: false, isolated: false, warnings: [] }
  }

  const repoRoot = await detectGitRoot(dir)
  if (!repoRoot) {
    // Non-git local directories automatically fall back to direct execution without error.
    return { dir, created: false, isolated: false, warnings: [] }
  }

  const relSubdir = relative(repoRoot, safeRealpath(dir))
  const resolveResultDir = (wtRoot: string) =>
    relSubdir && !relSubdir.startsWith('..') && existsSync(join(wtRoot, relSubdir))
      ? join(wtRoot, relSubdir)
      : wtRoot

  const worktreeRoot = worktreeDirFor(workRoot, ws.name, shortName)
  if (isGitWorktreeDir(worktreeRoot)) {
    return { dir: resolveResultDir(worktreeRoot), created: false, isolated: true, warnings: [] }
  }

  return withRepoLock(repoRoot, async () => {
    if (isGitWorktreeDir(worktreeRoot)) {
      return { dir: resolveResultDir(worktreeRoot), created: false, isolated: true, warnings: [] }
    }

    const startPoint = ws.baseBranch ?? 'HEAD'
    const hasStartPoint = await gitSucceeds(['-C', repoRoot, 'rev-parse', '--verify', startPoint])
    if (!hasStartPoint) {
      if (!ws.baseBranch) {
        return {
          dir,
          created: false,
          isolated: false,
          warnings: [
            `Repository ${repoRoot} has no commits yet; running directly in local directory.`,
          ],
        }
      }
      throw new Error(`project ${ws.name}: baseBranch not found: ${ws.baseBranch}`)
    }

    const warnings: string[] = []
    const porcelain = (await runGit(['-C', repoRoot, 'status', '--porcelain'])).trim()
    if (porcelain) {
      warnings.push(
        `Local checkout ${repoRoot} has uncommitted changes that are not included in the isolated worktree (branched from ${startPoint}).`,
      )
    }

    await gitSucceeds(['-C', repoRoot, 'worktree', 'prune'])
    prepareEmptyTargetDir(worktreeRoot)
    mkdirSync(dirname(worktreeRoot), { recursive: true })

    const branch = worktreeBranchName(shortName)
    const branchExists = await gitSucceeds([
      '-C',
      repoRoot,
      'show-ref',
      '--verify',
      '--quiet',
      `refs/heads/${branch}`,
    ])
    const addArgs = branchExists
      ? ['-C', repoRoot, 'worktree', 'add', '--', worktreeRoot, branch]
      : ['-C', repoRoot, 'worktree', 'add', '-b', branch, '--', worktreeRoot, startPoint]

    try {
      await runGit(addArgs)
    } catch (e) {
      if (!isGitWorktreeDir(worktreeRoot)) rmSync(worktreeRoot, { recursive: true, force: true })
      throw e
    }

    copyWorktreeIncludes(repoRoot, worktreeRoot)
    return { dir: resolveResultDir(worktreeRoot), created: true, isolated: true, warnings }
  })
}

async function resolveMirrorStartPoint(mirrorDir: string, desiredBranch?: string): Promise<string> {
  if (desiredBranch) {
    for (const ref of [
      `refs/remotes/origin/${desiredBranch}`,
      `refs/heads/${desiredBranch}`,
      desiredBranch,
    ]) {
      if (await gitSucceeds(['--git-dir', mirrorDir, 'rev-parse', '--verify', ref])) {
        return ref
      }
    }
    throw new Error(`branch not found in remote repository: ${desiredBranch}`)
  }
  for (const ref of ['refs/remotes/origin/HEAD', 'HEAD']) {
    if (await gitSucceeds(['--git-dir', mirrorDir, 'rev-parse', '--verify', ref])) {
      return ref
    }
  }
  return 'HEAD'
}

export async function prepareGitWorkspace(opts: {
  workRoot: string
  shortName: string
  workspace: Extract<ProjectWorkspace, { kind: 'git' }>
}): Promise<PreparedWorkspace> {
  const { workRoot, shortName, workspace: ws } = opts
  if (ws.gitUrl.startsWith('-') || ws.branch?.startsWith('-') || ws.baseBranch?.startsWith('-')) {
    throw new Error(`project ${ws.name}: invalid git clone arguments`)
  }

  const worktreeRoot = worktreeDirFor(workRoot, ws.name, shortName)
  if (isGitWorktreeDir(worktreeRoot)) {
    return { dir: worktreeRoot, created: false, isolated: true, warnings: [] }
  }

  const mirrorDir = bareMirrorDirFor(workRoot, ws.gitUrl)
  return withRepoLock(mirrorDir, async () => {
    if (isGitWorktreeDir(worktreeRoot)) {
      return { dir: worktreeRoot, created: false, isolated: true, warnings: [] }
    }

    if (!existsSync(join(mirrorDir, 'HEAD'))) {
      if (existsSync(mirrorDir)) rmSync(mirrorDir, { recursive: true, force: true })
      mkdirSync(dirname(mirrorDir), { recursive: true })
      try {
        await runGit(['clone', '--bare', '--', ws.gitUrl, mirrorDir])
        await runGit([
          '--git-dir',
          mirrorDir,
          'config',
          'remote.origin.fetch',
          '+refs/heads/*:refs/remotes/origin/*',
        ])
      } catch (e) {
        if (!existsSync(join(mirrorDir, 'HEAD')))
          rmSync(mirrorDir, { recursive: true, force: true })
        throw e
      }
    }

    await runGit(['--git-dir', mirrorDir, 'fetch', '--prune', 'origin'])
    const startPoint = await resolveMirrorStartPoint(mirrorDir, ws.baseBranch ?? ws.branch)

    await gitSucceeds(['--git-dir', mirrorDir, 'worktree', 'prune'])
    prepareEmptyTargetDir(worktreeRoot)
    mkdirSync(dirname(worktreeRoot), { recursive: true })

    const branch = worktreeBranchName(shortName)
    const branchExists = await gitSucceeds([
      '--git-dir',
      mirrorDir,
      'show-ref',
      '--verify',
      '--quiet',
      `refs/heads/${branch}`,
    ])
    const addArgs = branchExists
      ? ['--git-dir', mirrorDir, 'worktree', 'add', '--', worktreeRoot, branch]
      : ['--git-dir', mirrorDir, 'worktree', 'add', '-b', branch, '--', worktreeRoot, startPoint]

    try {
      await runGit(addArgs)
    } catch (e) {
      if (!isGitWorktreeDir(worktreeRoot)) rmSync(worktreeRoot, { recursive: true, force: true })
      throw e
    }

    return { dir: worktreeRoot, created: true, isolated: true, warnings: [] }
  })
}

async function removeAndPruneWorktree(
  gitPrefixArgs: string[],
  lockKey: string,
  worktreeDir: string,
): Promise<void> {
  await withRepoLock(lockKey, async () => {
    if (existsSync(worktreeDir)) {
      const removed = await gitSucceeds([
        ...gitPrefixArgs,
        'worktree',
        'remove',
        '--force',
        '--',
        worktreeDir,
      ])
      if (!removed && existsSync(worktreeDir)) {
        rmSync(worktreeDir, { recursive: true, force: true })
      }
    }
    await gitSucceeds([...gitPrefixArgs, 'worktree', 'prune'])
  })
}

function commonGitDirFromWorktree(worktreeDir: string): string | null {
  const dotGit = join(worktreeDir, '.git')
  if (!existsSync(dotGit)) return null
  try {
    if (!statSync(dotGit).isFile()) return null
    const content = readFileSync(dotGit, 'utf8')
    const match = /^gitdir:\s*(.+)$/m.exec(content)
    if (!match) return null
    const gitdir = resolve(worktreeDir, match[1].trim())
    const commondirFile = join(gitdir, 'commondir')
    if (existsSync(commondirFile)) {
      const rel = readFileSync(commondirFile, 'utf8').trim()
      if (rel) return safeRealpath(resolve(gitdir, rel))
    }
    return safeRealpath(resolve(gitdir, '../..'))
  } catch {
    return null
  }
}

export async function cleanupTicketWorktree(opts: {
  workRoot: string
  shortName: string
  workspace?: ProjectWorkspace
}): Promise<void> {
  const { workRoot, shortName, workspace } = opts
  if (workspace?.kind === 'local') {
    if (workspace.isolation === 'direct') return
    const worktreeDir = worktreeDirFor(workRoot, workspace.name, shortName)
    const dir = expandHome(workspace.path)
    const repoRoot = existsSync(dir) ? await detectGitRoot(dir) : null
    if (repoRoot) {
      await removeAndPruneWorktree(['-C', repoRoot], repoRoot, worktreeDir)
      return
    }
    const commonDir = commonGitDirFromWorktree(worktreeDir)
    if (commonDir) {
      await removeAndPruneWorktree(['--git-dir', commonDir], commonDir, worktreeDir)
      return
    }
    if (existsSync(worktreeDir)) rmSync(worktreeDir, { recursive: true, force: true })
    return
  }

  if (workspace?.kind === 'git') {
    const worktreeDir = worktreeDirFor(workRoot, workspace.name, shortName)
    const mirrorDir = bareMirrorDirFor(workRoot, workspace.gitUrl)
    if (existsSync(join(mirrorDir, 'HEAD'))) {
      await removeAndPruneWorktree(['--git-dir', mirrorDir], mirrorDir, worktreeDir)
      return
    }
    const commonDir = commonGitDirFromWorktree(worktreeDir)
    if (commonDir) {
      await removeAndPruneWorktree(['--git-dir', commonDir], commonDir, worktreeDir)
      return
    }
    if (existsSync(worktreeDir)) rmSync(worktreeDir, { recursive: true, force: true })
    return
  }

  // Fallback when workspace metadata is unavailable: scan workRoot/worktrees/*/<shortName>.
  const worktreesRoot = join(workRoot, 'worktrees')
  if (!existsSync(worktreesRoot)) return
  const targetSegment = sanitizePathSegment(shortName)
  for (const projectEntry of readdirSync(worktreesRoot, { withFileTypes: true })) {
    if (!projectEntry.isDirectory()) continue
    const candidate = join(worktreesRoot, projectEntry.name, targetSegment)
    if (!existsSync(candidate)) continue
    const commonDir = commonGitDirFromWorktree(candidate)
    if (commonDir) {
      await removeAndPruneWorktree(['--git-dir', commonDir], commonDir, candidate)
    } else {
      rmSync(candidate, { recursive: true, force: true })
    }
  }
}
