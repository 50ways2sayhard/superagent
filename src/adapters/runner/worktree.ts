// Runner-managed git worktrees: per-ticket isolation for local and remote git repositories,
// shared bare mirrors for remote URLs, .worktreeinclude copying, per-repo locking, and cleanup.
import { execFile } from 'node:child_process'
import { createHash } from 'node:crypto'
import fsPromises, {
  access,
  copyFile,
  lstat,
  mkdir,
  readdir,
  readFile,
  realpath,
  rename,
  rm,
  rmdir,
  stat,
  unlink,
} from 'node:fs/promises'
import { dirname, isAbsolute, join, relative, resolve } from 'node:path'
import { promisify } from 'node:util'
import { SAFE_GIT_CONFIG_ARGS } from '../../protocol/git-diff.ts'
import type { ProjectWorkspace } from '../../protocol/assignment.ts'
import { cleanEnv } from './agents/cli-agent.ts'
import { computeWorkingTreeSha, restoreTreeToWorkspace } from './checkpoints.ts'
import { expandHome } from './runtime.ts'

const execFileAsync = promisify(execFile)

const INCLUDE_IO_CONCURRENCY = 16

function createConcurrencyLimiter(limit: number) {
  let active = 0
  const queue: (() => void)[] = []
  return async function runLimited<T>(fn: () => Promise<T>): Promise<T> {
    if (active >= limit) {
      await new Promise<void>((resolveSlot) => {
        queue.push(resolveSlot)
      })
    }
    active++
    try {
      return await fn()
    } finally {
      active--
      queue.shift()?.()
    }
  }
}

async function removeTree(target: string): Promise<void> {
  const runLimited = createConcurrencyLimiter(INCLUDE_IO_CONCURRENCY)
  let st
  try {
    st = await lstat(target)
  } catch (e) {
    if ((e as NodeJS.ErrnoException)?.code === 'ENOENT') return
    await rm(target, { recursive: true, force: true })
    return
  }
  if (!st.isDirectory()) {
    await rm(target, { force: true })
    return
  }

  const walkRemove = async (dir: string): Promise<void> => {
    let entries
    try {
      entries = await runLimited(() => readdir(dir, { withFileTypes: true }))
    } catch (e) {
      if ((e as NodeJS.ErrnoException)?.code === 'ENOENT') return
      await rm(dir, { recursive: true, force: true })
      return
    }
    const subdirs: string[] = []
    const files: string[] = []
    for (const entry of entries) {
      const p = join(dir, entry.name)
      if (entry.isDirectory()) {
        subdirs.push(p)
      } else if (
        entry.isFile() ||
        entry.isSymbolicLink() ||
        entry.isBlockDevice() ||
        entry.isCharacterDevice() ||
        entry.isFIFO() ||
        entry.isSocket()
      ) {
        files.push(p)
      } else {
        let childStat
        try {
          childStat = await runLimited(() => lstat(p))
        } catch {
          continue
        }
        if (childStat.isDirectory()) subdirs.push(p)
        else files.push(p)
      }
    }
    await Promise.all(
      files.map((p) =>
        runLimited(async () => {
          try {
            await unlink(p)
          } catch (e) {
            if ((e as NodeJS.ErrnoException)?.code === 'ENOENT') return
            await rm(p, { recursive: true, force: true })
          }
        }),
      ),
    )
    for (const sub of subdirs) {
      await walkRemove(sub)
    }
    await runLimited(async () => {
      try {
        await rmdir(dir)
      } catch (e) {
        if ((e as NodeJS.ErrnoException)?.code === 'ENOENT') return
        await rm(dir, { recursive: true, force: true })
      }
    })
  }

  await walkRemove(target)
}

async function withKeyedLock<T>(
  locks: Map<string, Promise<void>>,
  key: string,
  fn: () => Promise<T>,
): Promise<T> {
  const prev = locks.get(key) ?? Promise.resolve()
  let release!: () => void
  const next = new Promise<void>((r) => {
    release = r
  })
  const tail = prev.then(() => next)
  locks.set(key, tail)
  await prev
  try {
    return await fn()
  } finally {
    release()
    if (locks.get(key) === tail) locks.delete(key)
  }
}

// In-process per-repository mutex keyed by canonical repository path.
const repoLocks = new Map<string, Promise<void>>()

// In-process per-worktree mutex keyed by resolved worktree path.
// Lock ordering: always acquire withWorktreeLock outside withRepoLock.
const worktreeLocks = new Map<string, Promise<void>>()

// Tracks bare mirrors initialized in this process so steady-state callers avoid
// acquiring withRepoLock just to check mirror readiness.
const initializedMirrors = new Set<string>()

// Single-flight map for concurrent `git fetch --prune origin` calls per mirrorDir.
const inFlightFetches = new Map<string, Promise<void>>()

export async function withRepoLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  return withKeyedLock(repoLocks, key, fn)
}

async function withWorktreeLock<T>(key: string, fn: () => Promise<T>): Promise<T> {
  return withKeyedLock(worktreeLocks, key, fn)
}

async function pathExists(p: string): Promise<boolean> {
  try {
    await access(p)
    return true
  } catch {
    return false
  }
}

async function safeRealpath(p: string): Promise<string> {
  try {
    return await realpath(p)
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
  const { stdout } = await execFileAsync('git', [...SAFE_GIT_CONFIG_ARGS, ...args], {
    ...(cwd ? { cwd } : {}),
    env: { ...cleanEnv(), GIT_TERMINAL_PROMPT: '0' },
  })
  return stdout
}

async function runGitWithInput(args: string[], input: string, cwd?: string): Promise<string> {
  return new Promise((resolvePromise, reject) => {
    const child = execFile(
      'git',
      args,
      {
        ...(cwd ? { cwd } : {}),
        env: { ...cleanEnv(), GIT_TERMINAL_PROMPT: '0' },
      },
      (err, stdout) => {
        if (err) reject(err)
        else resolvePromise(stdout)
      },
    )
    child.stdin?.on('error', () => {})
    child.stdin?.end(input)
  })
}

async function gitSucceeds(args: string[], cwd?: string): Promise<boolean> {
  try {
    await runGit(args, cwd)
    return true
  } catch {
    return false
  }
}

// Probe multiple refs/revisions in a single git subprocess.
async function probeGitRefs(
  gitPrefixArgs: string[],
  refs: string[],
): Promise<Map<string, boolean>> {
  const result = new Map<string, boolean>()
  const validCandidates: string[] = []
  for (const ref of refs) {
    if (!ref || /[\s\0]/.test(ref)) {
      result.set(ref, false)
    } else if (!result.has(ref)) {
      result.set(ref, false)
      validCandidates.push(ref)
    }
  }
  if (validCandidates.length === 0) return result
  try {
    const out = await runGitWithInput(
      [...gitPrefixArgs, 'cat-file', '--batch-check=%(objectname)'],
      `${validCandidates.join('\n')}\n`,
    )
    const lines = out.split(/\r?\n/)
    for (let i = 0; i < validCandidates.length; i++) {
      const line = (lines[i] ?? '').trim()
      result.set(validCandidates[i], /^[0-9a-f]{40,64}$/.test(line))
    }
  } catch {
    // Leave probed entries as false on git failure.
  }
  return result
}

async function registerWorktreeNoCheckout(
  gitPrefixArgs: string[],
  worktreeRoot: string,
  branch: string,
  startPoint: string,
  branchExists: boolean,
): Promise<void> {
  const addArgs = branchExists
    ? [...gitPrefixArgs, 'worktree', 'add', '--no-checkout', '--', worktreeRoot, branch]
    : [
        ...gitPrefixArgs,
        'worktree',
        'add',
        '--no-checkout',
        '-b',
        branch,
        '--',
        worktreeRoot,
        startPoint,
      ]

  try {
    await runGit(addArgs)
  } catch (firstError) {
    if (await isGitWorktreeDir(worktreeRoot)) {
      throw firstError
    }
    // Skip unconditional prune on the happy path; prune once and retry on stale-worktree failure.
    await gitSucceeds([...gitPrefixArgs, 'worktree', 'prune'])
    await runGit(addArgs)
  }
}

async function checkoutWorktreeOrCleanup(
  gitPrefixArgs: string[],
  lockKey: string,
  worktreeRoot: string,
): Promise<void> {
  try {
    await runGit(['-C', worktreeRoot, 'checkout', '--force'])
  } catch (e) {
    await removeTree(worktreeRoot).catch(() => {})
    await withRepoLock(lockKey, async () => {
      await gitSucceeds([...gitPrefixArgs, 'worktree', 'prune'])
    }).catch(() => {})
    throw e
  }
}

async function ensureBareMirror(mirrorDir: string, gitUrl: string): Promise<void> {
  if (initializedMirrors.has(mirrorDir) && (await pathExists(join(mirrorDir, 'HEAD')))) {
    return
  }
  await withRepoLock(mirrorDir, async () => {
    if (await pathExists(join(mirrorDir, 'HEAD'))) {
      initializedMirrors.add(mirrorDir)
      return
    }
    if (await pathExists(mirrorDir)) await removeTree(mirrorDir)
    await mkdir(dirname(mirrorDir), { recursive: true })
    try {
      await runGit(['clone', '--bare', '--', gitUrl, mirrorDir])
      await runGit([
        '--git-dir',
        mirrorDir,
        'config',
        'remote.origin.fetch',
        '+refs/heads/*:refs/remotes/origin/*',
      ])
      initializedMirrors.add(mirrorDir)
    } catch (e) {
      if (!(await pathExists(join(mirrorDir, 'HEAD')))) await removeTree(mirrorDir)
      throw e
    }
  })
}

async function fetchMirror(mirrorDir: string): Promise<void> {
  const existing = inFlightFetches.get(mirrorDir)
  if (existing) return existing
  const pending = withRepoLock(mirrorDir, async () => {
    await runGit(['--git-dir', mirrorDir, 'fetch', '--prune', 'origin'])
  }).finally(() => {
    if (inFlightFetches.get(mirrorDir) === pending) {
      inFlightFetches.delete(mirrorDir)
    }
  })
  inFlightFetches.set(mirrorDir, pending)
  return pending
}

export async function detectGitRoot(dir: string): Promise<string | null> {
  try {
    const out = (await runGit(['-C', dir, 'rev-parse', '--show-toplevel'])).trim()
    return out ? await safeRealpath(out) : null
  } catch {
    return null
  }
}

async function isGitWorktreeDir(dir: string): Promise<boolean> {
  return (await pathExists(dir)) && (await pathExists(join(dir, '.git')))
}

async function prepareEmptyTargetDir(dir: string): Promise<void> {
  if (!(await pathExists(dir))) return
  if ((await stat(dir)).isDirectory() && (await readdir(dir)).length === 0) {
    await removeTree(dir)
  } else {
    await rename(dir, `${dir}.preworktree-${Date.now()}`)
  }
}

const DEFAULT_SKIP_DIRS = new Set(['node_modules'])

function segmentReferencesDir(segment: string, dirName: string): boolean {
  if (segment === dirName) return true
  if (!/[^*?]/.test(segment)) return false
  return new RegExp(`^${globToRegex(segment)}$`).test(dirName)
}

interface IncludeRule {
  negated: boolean
  dirOnly: boolean
  anchored: boolean
  segments: string[]
  segmentRegexes: RegExp[]
  hasGlobstar: boolean
  firstGlobstarIndex: number
  regex: RegExp
}

interface ParsedIncludeRules {
  rules: IncludeRule[]
  referencedDirs: Set<string>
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

function parseWorktreeIncludeRules(content: string): ParsedIncludeRules {
  const rules: IncludeRule[] = []
  const referencedDirs = new Set<string>()
  for (const rawLine of content.split('\n')) {
    const line = rawLine.replace(/\r$/, '').trim()
    if (!line || line.startsWith('#')) continue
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
    const leadingSlash = pattern.startsWith('/')
    if (leadingSlash) pattern = pattern.slice(1)
    const hasSlash = pattern.includes('/')
    const anchored = leadingSlash || hasSlash
    const segments = pattern.split('/').filter(Boolean)
    if (segments.length === 0) continue
    const firstGlobstarIndex = segments.findIndex((seg) => seg.includes('**'))
    const hasGlobstar = firstGlobstarIndex !== -1
    const prefixCount = hasGlobstar ? firstGlobstarIndex : segments.length
    const segmentRegexes: RegExp[] = []
    for (let i = 0; i < prefixCount; i++) {
      segmentRegexes.push(new RegExp(`^${globToRegex(segments[i])}$`))
    }
    if (!negated) {
      for (const seg of segments) {
        for (const skipDir of DEFAULT_SKIP_DIRS) {
          if (!referencedDirs.has(skipDir) && segmentReferencesDir(seg, skipDir)) {
            referencedDirs.add(skipDir)
          }
        }
      }
    }
    const body = globToRegex(pattern)
    const prefix = anchored ? '^' : '(?:^|/)'
    const suffix = dirOnly ? '(?:/.*)?$' : '(?:/.*)?$'
    rules.push({
      negated,
      dirOnly,
      anchored,
      segments,
      segmentRegexes,
      hasGlobstar,
      firstGlobstarIndex,
      regex: new RegExp(`${prefix}${body}${suffix}`),
    })
  }
  return { rules, referencedDirs }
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

function canRuleMatchDirOrDescendant(
  rule: IncludeRule,
  relPosix: string,
  dirSegments: string[],
): boolean {
  if (!rule.anchored) return true
  if (rule.regex.test(relPosix)) return true
  if (!rule.hasGlobstar && dirSegments.length >= rule.segments.length) return false
  const limit = rule.hasGlobstar ? rule.firstGlobstarIndex : rule.segments.length
  const checkLen = Math.min(dirSegments.length, limit)
  for (let i = 0; i < checkLen; i++) {
    if (!rule.segmentRegexes[i].test(dirSegments[i])) return false
  }
  return true
}

function canDirContainMatch(relPosix: string, parsed: ParsedIncludeRules): boolean {
  const dirSegments = relPosix.split('/')
  for (const seg of dirSegments) {
    if (DEFAULT_SKIP_DIRS.has(seg) && !parsed.referencedDirs.has(seg)) {
      return false
    }
  }
  let canMatch = false
  for (const rule of parsed.rules) {
    if (rule.negated) {
      if (canMatch && rule.regex.test(relPosix)) {
        canMatch = false
      }
    } else if (!canMatch && canRuleMatchDirOrDescendant(rule, relPosix, dirSegments)) {
      canMatch = true
    }
  }
  return canMatch
}

export async function copyWorktreeIncludes(
  sourceRoot: string,
  worktreeDir: string,
): Promise<string[]> {
  const includeFile = join(sourceRoot, '.worktreeinclude')
  if (!(await pathExists(includeFile))) return []
  try {
    if (!(await stat(includeFile)).isFile()) return []
  } catch {
    return []
  }
  const parsed = parseWorktreeIncludeRules(await readFile(includeFile, 'utf8'))
  const { rules } = parsed
  if (rules.length === 0) return []

  const canonicalSource = await safeRealpath(sourceRoot)
  const copied: string[] = []
  const runLimited = createConcurrencyLimiter(INCLUDE_IO_CONCURRENCY)
  const createdDirs = new Map<string, Promise<void>>()

  const ensureDir = (dir: string): Promise<void> => {
    let pending = createdDirs.get(dir)
    if (!pending) {
      pending = mkdir(dir, { recursive: true }).then(() => undefined)
      createdDirs.set(dir, pending)
    }
    return pending
  }

  const copyMatchedFile = async (absPath: string, relPosix: string): Promise<void> => {
    const dest = join(worktreeDir, relPosix)
    await runLimited(async () => {
      if (await pathExists(dest)) return
      await ensureDir(dirname(dest))
      await copyFile(absPath, dest)
      copied.push(relPosix)
    })
  }

  const walk = async (absDir: string, relDir: string): Promise<void> => {
    let entries
    try {
      entries = await runLimited(() => fsPromises.readdir(absDir, { withFileTypes: true }))
    } catch {
      return
    }
    const tasks: Promise<void>[] = []
    for (const entry of entries) {
      if (entry.name === '.git') continue
      const absPath = join(absDir, entry.name)
      const relPosix = relDir ? `${relDir}/${entry.name}` : entry.name

      if (entry.isDirectory()) {
        if (!canDirContainMatch(relPosix, parsed)) continue
        tasks.push(walk(absPath, relPosix))
      } else if (entry.isFile()) {
        if (!matchesIncludeRules(relPosix, false, rules)) continue
        tasks.push(copyMatchedFile(absPath, relPosix))
      } else if (entry.isSymbolicLink()) {
        const fileMatches = matchesIncludeRules(relPosix, false, rules)
        const dirCanMatch = canDirContainMatch(relPosix, parsed)
        if (!fileMatches && !dirCanMatch) continue
        tasks.push(
          (async () => {
            const targetKind = await runLimited(async () => {
              const real = await safeRealpath(absPath)
              if (!isInsideRoot(real, canonicalSource)) return 'skip' as const
              try {
                const st = await stat(real)
                if (st.isDirectory()) return 'dir' as const
                if (st.isFile()) return 'file' as const
                return 'skip' as const
              } catch {
                return 'skip' as const
              }
            })
            if (targetKind === 'dir') {
              if (dirCanMatch) await walk(absPath, relPosix)
            } else if (targetKind === 'file') {
              if (fileMatches) await copyMatchedFile(absPath, relPosix)
            }
          })(),
        )
      } else if (
        !entry.isBlockDevice() &&
        !entry.isCharacterDevice() &&
        !entry.isFIFO() &&
        !entry.isSocket()
      ) {
        const fileMatches = matchesIncludeRules(relPosix, false, rules)
        const dirCanMatch = canDirContainMatch(relPosix, parsed)
        if (!fileMatches && !dirCanMatch) continue
        // Fallback for filesystems where Dirent type is unknown (DT_UNKNOWN).
        tasks.push(
          (async () => {
            const targetKind = await runLimited(async () => {
              let st
              try {
                st = await lstat(absPath)
              } catch {
                return 'skip' as const
              }
              if (st.isSymbolicLink()) {
                const real = await safeRealpath(absPath)
                if (!isInsideRoot(real, canonicalSource)) return 'skip' as const
                try {
                  st = await stat(real)
                } catch {
                  return 'skip' as const
                }
              }
              if (st.isDirectory()) return 'dir' as const
              if (st.isFile()) return 'file' as const
              return 'skip' as const
            })
            if (targetKind === 'dir') {
              if (dirCanMatch) await walk(absPath, relPosix)
            } else if (targetKind === 'file') {
              if (fileMatches) await copyMatchedFile(absPath, relPosix)
            }
          })(),
        )
      }
    }
    await Promise.all(tasks)
  }

  await walk(canonicalSource, '')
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
  copyIncludes?: (sourceRoot: string, worktreeDir: string) => Promise<string[]>
}): Promise<PreparedWorkspace> {
  const { workRoot, shortName, workspace: ws, copyIncludes = copyWorktreeIncludes } = opts
  const dir = expandHome(ws.path)
  if (!(await pathExists(dir))) {
    throw new Error(`project ${ws.name}: local directory not found: ${dir}`)
  }
  if (!(await stat(dir)).isDirectory()) {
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

  const relSubdir = relative(repoRoot, await safeRealpath(dir))
  const resolveResultDir = async (wtRoot: string): Promise<string> =>
    relSubdir && !relSubdir.startsWith('..') && (await pathExists(join(wtRoot, relSubdir)))
      ? join(wtRoot, relSubdir)
      : wtRoot

  const worktreeRoot = worktreeDirFor(workRoot, ws.name, shortName)
  return withWorktreeLock(resolve(worktreeRoot), async () => {
    if (await isGitWorktreeDir(worktreeRoot)) {
      return {
        dir: await resolveResultDir(worktreeRoot),
        created: false,
        isolated: true,
        warnings: [],
      }
    }

    await prepareEmptyTargetDir(worktreeRoot)
    await mkdir(dirname(worktreeRoot), { recursive: true })

    const startPoint = ws.baseBranch ?? 'HEAD'
    const branch = worktreeBranchName(shortName)

    let outcome:
      | { kind: 'existing' }
      | { kind: 'direct'; result: PreparedWorkspace }
      | { kind: 'created' }
    try {
      outcome = await withRepoLock(repoRoot, async () => {
        if (await isGitWorktreeDir(worktreeRoot)) {
          return { kind: 'existing' as const }
        }

        const branchRef = `refs/heads/${branch}`
        const probed = await probeGitRefs(['-C', repoRoot], [startPoint, branchRef])
        if (!probed.get(startPoint)) {
          if (!ws.baseBranch) {
            return {
              kind: 'direct' as const,
              result: {
                dir,
                created: false,
                isolated: false,
                warnings: [
                  `Repository ${repoRoot} has no commits yet; running directly in local directory.`,
                ],
              },
            }
          }
          throw new Error(`project ${ws.name}: baseBranch not found: ${ws.baseBranch}`)
        }

        await registerWorktreeNoCheckout(
          ['-C', repoRoot],
          worktreeRoot,
          branch,
          startPoint,
          probed.get(branchRef) === true,
        )

        return { kind: 'created' as const }
      })
    } catch (e) {
      if (!(await isGitWorktreeDir(worktreeRoot))) {
        await removeTree(worktreeRoot).catch(() => {})
      }
      throw e
    }

    if (outcome.kind === 'direct') {
      return outcome.result
    }
    if (outcome.kind === 'existing') {
      return {
        dir: await resolveResultDir(worktreeRoot),
        created: false,
        isolated: true,
        warnings: [],
      }
    }

    const statusPromise = runGit([
      '--no-optional-locks',
      '-C',
      repoRoot,
      'status',
      '--porcelain',
    ]).catch(() => '')
    await checkoutWorktreeOrCleanup(['-C', repoRoot], repoRoot, worktreeRoot)

    const warnings: string[] = []
    if ((await statusPromise).trim()) {
      warnings.push(
        `Local checkout ${repoRoot} has uncommitted changes that are not included in the isolated worktree (branched from ${startPoint}).`,
      )
    }

    await copyIncludes(repoRoot, worktreeRoot)
    return {
      dir: await resolveResultDir(worktreeRoot),
      created: true,
      isolated: true,
      warnings,
    }
  })
}

async function resolveMirrorRefs(
  mirrorDir: string,
  branch: string,
  desiredBranch?: string,
): Promise<{ startPoint: string; branchExists: boolean }> {
  const branchRef = `refs/heads/${branch}`
  const startCandidates = desiredBranch
    ? [`refs/remotes/origin/${desiredBranch}`, `refs/heads/${desiredBranch}`, desiredBranch]
    : ['refs/remotes/origin/HEAD', 'HEAD']
  const probed = await probeGitRefs(['--git-dir', mirrorDir], [...startCandidates, branchRef])

  let startPoint: string | undefined
  for (const ref of startCandidates) {
    if (probed.get(ref)) {
      startPoint = ref
      break
    }
  }
  if (!startPoint) {
    if (desiredBranch) {
      throw new Error(`branch not found in remote repository: ${desiredBranch}`)
    }
    startPoint = 'HEAD'
  }
  return { startPoint, branchExists: probed.get(branchRef) === true }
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
  const mirrorDir = bareMirrorDirFor(workRoot, ws.gitUrl)

  return withWorktreeLock(resolve(worktreeRoot), async () => {
    if (await isGitWorktreeDir(worktreeRoot)) {
      return { dir: worktreeRoot, created: false, isolated: true, warnings: [] }
    }

    await ensureBareMirror(mirrorDir, ws.gitUrl)
    await fetchMirror(mirrorDir)

    await prepareEmptyTargetDir(worktreeRoot)
    await mkdir(dirname(worktreeRoot), { recursive: true })

    const branch = worktreeBranchName(shortName)
    let outcome: { kind: 'existing' } | { kind: 'created' }
    try {
      outcome = await withRepoLock(mirrorDir, async () => {
        if (await isGitWorktreeDir(worktreeRoot)) {
          return { kind: 'existing' as const }
        }

        const { startPoint, branchExists } = await resolveMirrorRefs(
          mirrorDir,
          branch,
          ws.baseBranch ?? ws.branch,
        )
        await registerWorktreeNoCheckout(
          ['--git-dir', mirrorDir],
          worktreeRoot,
          branch,
          startPoint,
          branchExists,
        )
        return { kind: 'created' as const }
      })
    } catch (e) {
      if (!(await isGitWorktreeDir(worktreeRoot))) {
        await removeTree(worktreeRoot).catch(() => {})
      }
      throw e
    }

    if (outcome.kind === 'existing') {
      return { dir: worktreeRoot, created: false, isolated: true, warnings: [] }
    }

    await checkoutWorktreeOrCleanup(['--git-dir', mirrorDir], mirrorDir, worktreeRoot)
    return { dir: worktreeRoot, created: true, isolated: true, warnings: [] }
  })
}

async function removeAndPruneWorktree(
  gitPrefixArgs: string[],
  lockKey: string,
  worktreeDir: string,
): Promise<void> {
  await withWorktreeLock(resolve(worktreeDir), async () => {
    const gitdir = await worktreeGitDir(worktreeDir)
    const isLocked = gitdir ? await pathExists(join(gitdir, 'locked')) : false
    if (await pathExists(worktreeDir)) {
      await removeTree(worktreeDir)
    }
    await withRepoLock(lockKey, async () => {
      if (isLocked) {
        await gitSucceeds([...gitPrefixArgs, 'worktree', 'unlock', '--', worktreeDir])
      }
      await gitSucceeds([...gitPrefixArgs, 'worktree', 'prune'])
    })
  })
}

async function worktreeGitDir(worktreeDir: string): Promise<string | null> {
  const dotGit = join(worktreeDir, '.git')
  if (!(await pathExists(dotGit))) return null
  try {
    if (!(await stat(dotGit)).isFile()) return null
    const content = await readFile(dotGit, 'utf8')
    const match = /^gitdir:\s*(.+)$/m.exec(content)
    if (!match) return null
    return resolve(worktreeDir, match[1].trim())
  } catch {
    return null
  }
}

async function commonGitDirFromWorktree(worktreeDir: string): Promise<string | null> {
  const gitdir = await worktreeGitDir(worktreeDir)
  if (!gitdir) return null
  try {
    const commondirFile = join(gitdir, 'commondir')
    if (await pathExists(commondirFile)) {
      const rel = (await readFile(commondirFile, 'utf8')).trim()
      if (rel) return await safeRealpath(resolve(gitdir, rel))
    }
    return await safeRealpath(resolve(gitdir, '../..'))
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
    const repoRoot = (await pathExists(dir)) ? await detectGitRoot(dir) : null
    if (repoRoot) {
      await removeAndPruneWorktree(['-C', repoRoot], repoRoot, worktreeDir)
      return
    }
    const commonDir = await commonGitDirFromWorktree(worktreeDir)
    if (commonDir) {
      await removeAndPruneWorktree(['--git-dir', commonDir], commonDir, worktreeDir)
      return
    }
    if (await pathExists(worktreeDir)) await removeTree(worktreeDir)
    return
  }

  if (workspace?.kind === 'git') {
    const worktreeDir = worktreeDirFor(workRoot, workspace.name, shortName)
    const mirrorDir = bareMirrorDirFor(workRoot, workspace.gitUrl)
    if (await pathExists(join(mirrorDir, 'HEAD'))) {
      await removeAndPruneWorktree(['--git-dir', mirrorDir], mirrorDir, worktreeDir)
      return
    }
    const commonDir = await commonGitDirFromWorktree(worktreeDir)
    if (commonDir) {
      await removeAndPruneWorktree(['--git-dir', commonDir], commonDir, worktreeDir)
      return
    }
    if (await pathExists(worktreeDir)) await removeTree(worktreeDir)
    return
  }

  // Fallback when workspace metadata is unavailable: scan workRoot/worktrees/*/<shortName>.
  const worktreesRoot = join(workRoot, 'worktrees')
  if (!(await pathExists(worktreesRoot))) return
  const targetSegment = sanitizePathSegment(shortName)
  let projectEntries
  try {
    projectEntries = await readdir(worktreesRoot, { withFileTypes: true })
  } catch {
    return
  }
  for (const projectEntry of projectEntries) {
    if (!projectEntry.isDirectory()) continue
    const candidate = join(worktreesRoot, projectEntry.name, targetSegment)
    if (!(await pathExists(candidate))) continue
    const commonDir = await commonGitDirFromWorktree(candidate)
    if (commonDir) {
      await removeAndPruneWorktree(['--git-dir', commonDir], commonDir, candidate)
    } else {
      await removeTree(candidate)
    }
  }
}

export async function prepareBranchedWorkspace(opts: {
  workRoot: string
  parentShortName: string
  parentWorkspaceDir?: string
  childShortName: string
  workspace: ProjectWorkspace
  checkpointRef?: string
}): Promise<{ ok: true; workspaceDir: string; isolated: boolean } | { ok: false; error: string }> {
  const {
    workRoot,
    parentShortName,
    parentWorkspaceDir,
    childShortName,
    workspace,
    checkpointRef,
  } = opts

  const childWorkspace: ProjectWorkspace =
    workspace.kind === 'local' ? { ...workspace, isolation: 'worktree' } : workspace
  let createdWorktree = false

  try {
    // Always isolate branched child tickets in their own git worktree when the workspace is a git repo.
    const prepared =
      childWorkspace.kind === 'local'
        ? await prepareLocalWorkspace({
            workRoot,
            shortName: childShortName,
            workspace: childWorkspace,
          })
        : await prepareGitWorkspace({
            workRoot,
            shortName: childShortName,
            workspace: childWorkspace,
          })

    if (!prepared.isolated) {
      return { ok: true, workspaceDir: prepared.dir, isolated: false }
    }
    createdWorktree = prepared.created

    let treeIsh = checkpointRef
    if (!treeIsh) {
      let sourceDir = parentWorkspaceDir
      if (!sourceDir) {
        const parentWt = worktreeDirFor(workRoot, workspace.name, parentShortName)
        if (await isGitWorktreeDir(parentWt)) {
          sourceDir = parentWt
        } else if (workspace.kind === 'local') {
          sourceDir = expandHome(workspace.path)
        }
      }
      if (sourceDir && (await pathExists(sourceDir))) {
        // Note: computeWorkingTreeSha uses a temporary GIT_INDEX_FILE and `git write-tree`
        // (creating a tree object in .git/objects) without modifying parent working-tree
        // files, staging index, or refs.
        const snapshotTree = await computeWorkingTreeSha(sourceDir)
        if (snapshotTree) treeIsh = snapshotTree
      }
    }

    if (treeIsh) {
      const restored = await restoreTreeToWorkspace({
        workspaceDir: prepared.dir,
        treeIsh,
      })
      if (!restored.ok) {
        if (createdWorktree) {
          await cleanupTicketWorktree({
            workRoot,
            shortName: childShortName,
            workspace: childWorkspace,
          }).catch(() => {})
        }
        return { ok: false, error: restored.error }
      }
    }

    return { ok: true, workspaceDir: prepared.dir, isolated: true }
  } catch (e) {
    if (createdWorktree) {
      await cleanupTicketWorktree({
        workRoot,
        shortName: childShortName,
        workspace: childWorkspace,
      }).catch(() => {})
    }
    return { ok: false, error: e instanceof Error ? e.message : String(e) }
  }
}
