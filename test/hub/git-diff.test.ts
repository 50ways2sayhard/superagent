import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { monitorEventLoopDelay } from 'node:perf_hooks'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import {
  buildReadOnlyGitArgs,
  findGitRepoRoot,
  getGitFileDiff,
  getGitStatus,
  listGitCommits,
  listGitRefs,
  MAX_DIFF_BYTES,
  verifyGitDiffTargets,
  verifyGitDiffTargetsSync,
} from '../../src/hub/shared/git-diff.ts'
import { cleanGitDiffTarget, diffTargetDedupeKey } from '../../src/protocol/git-diff.ts'

function git(cwd: string, args: string[]) {
  execFileSync('git', args, {
    cwd,
    stdio: 'pipe',
    env: {
      ...process.env,
      GIT_AUTHOR_NAME: 'Test User',
      GIT_AUTHOR_EMAIL: 'test@example.com',
      GIT_COMMITTER_NAME: 'Test User',
      GIT_COMMITTER_EMAIL: 'test@example.com',
    },
  })
}

function makeTempDir(t: test.TestContext, prefix: string): string {
  const dir = mkdtempSync(join(tmpdir(), prefix))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return dir
}

function initRepo(dir: string) {
  git(dir, ['init', '-b', 'main'])
  writeFileSync(join(dir, 'README.md'), 'line 1\nline 2\nline 3\n')
  writeFileSync(join(dir, 'remove_me.txt'), 'goodbye\nworld\n')
  git(dir, ['add', '.'])
  git(dir, ['commit', '-m', 'initial commit'])
}

test('getGitStatus and getGitFileDiff list modified, added, deleted, and untracked files in working tree', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-diff-working-')
  initRepo(repoDir)

  // Modify tracked file
  writeFileSync(join(repoDir, 'README.md'), 'line 1\nline 2 updated\nline 3\nline 4\n')
  // Stage a newly added file
  writeFileSync(join(repoDir, 'staged.ts'), 'export const x = 1\nexport const y = 2\n')
  git(repoDir, ['add', 'staged.ts'])
  // Delete a tracked file
  unlinkSync(join(repoDir, 'remove_me.txt'))
  // Add an untracked file
  writeFileSync(join(repoDir, 'notes.txt'), 'untracked line 1\nuntracked line 2\n')

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status), `unexpected error: ${'error' in status ? status.error : ''}`)
  assert.equal(status.isGitRepo, true)
  assert.equal(status.branch, 'main')
  assert.equal(status.scope, 'working')

  const byPath = new Map(status.files.map((f) => [f.path, f]))
  assert.equal(byPath.get('README.md')?.status, 'M')
  assert.equal(byPath.get('README.md')?.added, 2)
  assert.equal(byPath.get('README.md')?.removed, 1)
  assert.equal(byPath.get('staged.ts')?.status, 'A')
  assert.equal(byPath.get('staged.ts')?.added, 2)
  assert.equal(byPath.get('remove_me.txt')?.status, 'D')
  assert.equal(byPath.get('remove_me.txt')?.removed, 2)
  assert.equal(byPath.get('notes.txt')?.status, '?')
  assert.equal(byPath.get('notes.txt')?.added, 2)

  // Diff for modified file
  const modDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'README.md',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in modDiff))
  assert.equal(modDiff.binary, false)
  assert.equal(modDiff.truncated, false)
  assert.match(modDiff.diff, /-line 2/)
  assert.match(modDiff.diff, /\+line 2 updated/)
  assert.match(modDiff.diff, /\+line 4/)

  // Diff for untracked file
  const untrackedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'notes.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in untrackedDiff))
  assert.equal(untrackedDiff.status, '?')
  assert.equal(untrackedDiff.added, 2)
  assert.match(untrackedDiff.diff, /\+untracked line 1/)

  // Diff for deleted file
  const deletedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'remove_me.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in deletedDiff))
  assert.equal(deletedDiff.status, 'D')
  assert.match(deletedDiff.diff, /-goodbye/)
})

test('getGitStatus and getGitFileDiff support base branch scope', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-diff-base-')
  initRepo(repoDir)

  git(repoDir, ['checkout', '-b', 'feat/diff'])
  writeFileSync(join(repoDir, 'feature.ts'), 'export const feature = true\n')
  git(repoDir, ['add', 'feature.ts'])
  git(repoDir, ['commit', '-m', 'add feature'])

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({
    path: repoDir,
    scope: 'base',
    baseRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in status))
  assert.equal(status.scope, 'base')
  assert.equal(status.baseRef, 'main')
  assert.equal(status.files.length, 1)
  assert.equal(status.files[0].path, 'feature.ts')
  assert.equal(status.files[0].status, 'A')

  const diff = await getGitFileDiff({
    path: repoDir,
    filePath: 'feature.ts',
    scope: 'base',
    baseRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in diff))
  assert.match(diff.diff, /\+export const feature = true/)

  // Reject option-like baseRef to prevent git flag injection
  const badRef = await getGitStatus({
    path: repoDir,
    scope: 'base',
    baseRef: '--exec=evil',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in badRef)
  assert.equal(badRef.status, 400)
})

test('getGitStatus and getGitFileDiff handle non-git directories cleanly', async (t) => {
  const plainDir = makeTempDir(t, 'sa-non-git-')
  writeFileSync(join(plainDir, 'hello.txt'), 'hello\n')
  const projects: ProjectConfig[] = [{ name: 'plain', kind: 'local', path: plainDir }]

  const status = await getGitStatus({ path: plainDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status))
  assert.equal(status.isGitRepo, false)
  assert.deepEqual(status.files, [])

  const diff = await getGitFileDiff({
    path: plainDir,
    filePath: 'hello.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in diff)
  assert.equal(diff.status, 400)
})

test('path boundary enforcement, symlink escape blocking, and sensitive file blocking for non-admins', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-guard-proj-')
  const outsideDir = makeTempDir(t, 'sa-git-guard-outside-')
  initRepo(repoDir)
  writeFileSync(join(outsideDir, 'secret_outside.txt'), 'outside\n')
  writeFileSync(join(repoDir, '.env'), 'API_KEY=supersecret\n')
  writeFileSync(join(repoDir, 'normal.txt'), 'ok\n')
  symlinkSync(join(outsideDir, 'secret_outside.txt'), join(repoDir, 'escape.txt'))

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // Non-admin cannot inspect outside project
  const outsideStatus = await getGitStatus({
    path: outsideDir,
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in outsideStatus)
  assert.equal(outsideStatus.status, 403)
  assert.equal(outsideStatus.code, 'CUSTOM_PATH_FORBIDDEN')

  // Non-admin status filters out .env and escaping symlink
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status))
  const paths = status.files.map((f) => f.path)
  assert.ok(paths.includes('normal.txt'))
  assert.ok(!paths.includes('.env'))
  assert.ok(!paths.includes('escape.txt'))

  // Non-admin diff blocks sensitive .env file
  const envDiff = await getGitFileDiff({
    path: repoDir,
    filePath: '.env',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in envDiff)
  assert.equal(envDiff.status, 403)
  assert.equal(envDiff.code, 'SENSITIVE_FILE_BLOCKED')

  // Non-admin diff blocks escaping symlink
  const escapeDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'escape.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in escapeDiff)
  assert.equal(escapeDiff.status, 403)
  assert.equal(escapeDiff.code, 'CUSTOM_PATH_FORBIDDEN')

  // Non-admin diff blocks traversal outside repo
  const traversalDiff = await getGitFileDiff({
    path: repoDir,
    filePath: '../outside.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in traversalDiff)
  assert.equal(traversalDiff.status, 403)
})

test('binary file handling and 512 KiB diff truncation', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-bin-trunc-')
  initRepo(repoDir)

  // Tracked binary file modified
  const binPath = join(repoDir, 'image.bin')
  writeFileSync(binPath, Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x00, 0x01, 0x02]))
  git(repoDir, ['add', 'image.bin'])
  git(repoDir, ['commit', '-m', 'add binary'])
  writeFileSync(binPath, Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x00, 0xff, 0xfe]))

  // Untracked binary file
  writeFileSync(join(repoDir, 'new.bin'), Buffer.from([0x00, 0x01, 0x02, 0x03]))

  // Large modified file exceeding 512 KiB
  const bigPath = join(repoDir, 'large.txt')
  writeFileSync(bigPath, 'seed\n')
  git(repoDir, ['add', 'large.txt'])
  git(repoDir, ['commit', '-m', 'add large seed'])
  const line = `${'a'.repeat(120)}\n`
  writeFileSync(bigPath, line.repeat(6000)) // ~726 KiB

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status))
  const byPath = new Map(status.files.map((f) => [f.path, f]))
  assert.equal(byPath.get('image.bin')?.binary, true)
  assert.equal(byPath.get('new.bin')?.binary, true)

  // Tracked binary diff returns binary: true and empty diff
  const binDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'image.bin',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in binDiff))
  assert.equal(binDiff.binary, true)
  assert.equal(binDiff.diff, '')

  // Untracked binary diff returns binary: true and empty diff
  const newBinDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'new.bin',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in newBinDiff))
  assert.equal(newBinDiff.binary, true)
  assert.equal(newBinDiff.diff, '')

  // Large text diff is capped at 512 KiB and marked truncated
  const largeDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'large.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in largeDiff))
  assert.equal(largeDiff.binary, false)
  assert.equal(largeDiff.truncated, true)
  assert.ok(Buffer.byteLength(largeDiff.diff, 'utf8') <= MAX_DIFF_BYTES)
})

// Keep mkdirSync referenced if needed for subdirs test
test('subdirectory inside project root resolves to git repo while keeping project boundary', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-sub-')
  initRepo(repoDir)
  const subDir = join(repoDir, 'packages', 'app')
  mkdirSync(subDir, { recursive: true })
  writeFileSync(join(subDir, 'index.ts'), 'export const ok = true\n')

  const projects: ProjectConfig[] = [{ name: 'app', kind: 'local', path: subDir }]
  const status = await getGitStatus({ path: subDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status))
  assert.equal(status.isGitRepo, true)
  assert.deepEqual(
    status.files.map((f) => f.path),
    ['packages/app/index.ts'],
  )
})

test('read-only git invocations pass safe config flags and tolerate existing index.lock', async (t) => {
  assert.deepEqual(buildReadOnlyGitArgs(['status', '--porcelain=v1', '-uall', '-z']), [
    '--no-optional-locks',
    '-c',
    'core.fsmonitor=false',
    '-c',
    'core.hooksPath=/dev/null',
    '-c',
    'protocol.ext.allow=never',
    'status',
    '--porcelain=v1',
    '-uall',
    '-z',
  ])

  const repoDir = makeTempDir(t, 'sa-git-no-lock-')
  initRepo(repoDir)
  writeFileSync(join(repoDir, 'README.md'), 'line 1\nline 2 modified\nline 3\n')
  // Simulate a concurrent git operation holding .git/index.lock
  writeFileSync(join(repoDir, '.git', 'index.lock'), 'locked\n')

  // Configure a malicious repo-local core.fsmonitor that would create a marker file if executed.
  const markerPath = join(repoDir, 'fsmonitor-executed.marker')
  git(repoDir, ['config', 'core.fsmonitor', `touch "${markerPath}"`])

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status), `unexpected error: ${'error' in status ? status.error : ''}`)
  assert.equal(status.files.length, 1)
  assert.equal(status.files[0].path, 'README.md')
  assert.equal(status.files[0].status, 'M')
  assert.equal(existsSync(markerPath), false, 'core.fsmonitor must not execute during getGitStatus')
})

test('getGitStatus and getGitFileDiff surface clear 413 errors on maxBuffer overflow', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-maxbuf-')
  initRepo(repoDir)

  for (let i = 0; i < 10; i++) {
    writeFileSync(join(repoDir, `changed-file-with-long-name-${i}.txt`), `content ${i}\n`)
  }
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // Working tree status overflow
  const workingOverflow = await getGitStatus({
    path: repoDir,
    projects,
    allowHostPaths: false,
    maxBuffer: 64,
  })
  assert.ok('error' in workingOverflow)
  assert.equal(workingOverflow.status, 413)
  assert.equal(workingOverflow.error, 'too many changes to list')

  // Base branch scope status overflow
  git(repoDir, ['checkout', '-b', 'feat/many'])
  git(repoDir, ['add', '.'])
  git(repoDir, ['commit', '-m', 'add many files'])
  const baseOverflow = await getGitStatus({
    path: repoDir,
    scope: 'base',
    baseRef: 'main',
    projects,
    allowHostPaths: false,
    maxBuffer: 64,
  })
  assert.ok('error' in baseOverflow)
  assert.equal(baseOverflow.status, 413)
  assert.equal(baseOverflow.error, 'too many changes to list')

  // Single-file diff overflow
  writeFileSync(join(repoDir, 'README.md'), `${'x'.repeat(200)}\n`)
  const diffOverflow = await getGitFileDiff({
    path: repoDir,
    filePath: 'README.md',
    projects,
    allowHostPaths: false,
    maxBuffer: 64,
  })
  assert.ok('error' in diffOverflow)
  assert.equal(diffOverflow.status, 413)
  assert.equal(diffOverflow.error, 'diff output too large to display')
})

test('chunked untracked file inspection handles empty, multi-chunk, no-trailing-newline, and binary probe boundaries', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-untracked-chunks-')
  initRepo(repoDir)

  // Empty file
  writeFileSync(join(repoDir, '01-empty.txt'), '')
  // Single line without trailing newline
  writeFileSync(join(repoDir, '02-no-nl.txt'), 'hello world')
  // Multi-line without trailing newline
  writeFileSync(join(repoDir, '03-multi-no-nl.txt'), 'a\nb\nc')
  // Multi-chunk text file (> 64 KiB, ~150 KiB) with trailing newline
  const chunkLine = `${'x'.repeat(99)}\n` // 100 bytes per line
  writeFileSync(join(repoDir, '04-multichunk-nl.txt'), chunkLine.repeat(1500))
  // Multi-chunk text file (> 64 KiB) without trailing newline
  writeFileSync(join(repoDir, '05-multichunk-no-nl.txt'), `${chunkLine.repeat(700)}tail`)
  // Large text file (> 512 KiB MAX_DIFF_BYTES): 6000 lines * 100 bytes = 600 KiB
  // First 512 KiB (524288 bytes) contains 5242 complete 100-byte lines + 88 bytes of line 5243 => 5243 lines
  writeFileSync(join(repoDir, '06-over-max.txt'), chunkLine.repeat(6000))
  // Binary file > 8 KiB with NUL byte inside first 8 KiB
  const binEarly = Buffer.alloc(200 * 1024, 0x41)
  binEarly[4096] = 0x00
  writeFileSync(join(repoDir, '07-binary-early.bin'), binEarly)
  // Binary file with NUL byte at offset 8191 (last byte of 8 KiB probe)
  const binEdge = Buffer.alloc(16 * 1024, 0x41)
  binEdge[8191] = 0x00
  writeFileSync(join(repoDir, '08-binary-edge.bin'), binEdge)
  // File with NUL byte at offset 8192 (just past 8 KiB probe) -> treated as text
  const nulAfterProbe = Buffer.alloc(10 * 1024, 0x41)
  nulAfterProbe[8192] = 0x00
  writeFileSync(join(repoDir, '09-nul-after-probe.txt'), nulAfterProbe)

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const origAlloc = Buffer.alloc
  let largeAllocBytes = 0
  let maxSingleAlloc = 0
  Buffer.alloc = ((size: number, ...rest: unknown[]) => {
    if (size >= 64 * 1024) {
      largeAllocBytes += size
      if (size > maxSingleAlloc) maxSingleAlloc = size
    }
    return (origAlloc as (...args: unknown[]) => Buffer)(size, ...rest)
  }) as typeof Buffer.alloc

  let status
  try {
    status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  } finally {
    Buffer.alloc = origAlloc
  }

  assert.ok(!('error' in status))
  // Worker buffers are 64 KiB chunks, never 512 KiB per file
  assert.ok(maxSingleAlloc <= 64 * 1024, `expected <= 64 KiB alloc, got ${maxSingleAlloc}`)
  assert.ok(
    largeAllocBytes <= 16 * 64 * 1024,
    `expected <= 1 MiB total alloc, got ${largeAllocBytes}`,
  )

  const byPath = new Map(status.files.map((f) => [f.path, f]))
  assert.deepEqual(
    { added: byPath.get('01-empty.txt')?.added, binary: byPath.get('01-empty.txt')?.binary },
    { added: 0, binary: false },
  )
  assert.deepEqual(
    { added: byPath.get('02-no-nl.txt')?.added, binary: byPath.get('02-no-nl.txt')?.binary },
    { added: 1, binary: false },
  )
  assert.deepEqual(
    {
      added: byPath.get('03-multi-no-nl.txt')?.added,
      binary: byPath.get('03-multi-no-nl.txt')?.binary,
    },
    { added: 3, binary: false },
  )
  assert.deepEqual(
    {
      added: byPath.get('04-multichunk-nl.txt')?.added,
      binary: byPath.get('04-multichunk-nl.txt')?.binary,
    },
    { added: 1500, binary: false },
  )
  assert.deepEqual(
    {
      added: byPath.get('05-multichunk-no-nl.txt')?.added,
      binary: byPath.get('05-multichunk-no-nl.txt')?.binary,
    },
    { added: 701, binary: false },
  )
  assert.deepEqual(
    {
      added: byPath.get('06-over-max.txt')?.added,
      binary: byPath.get('06-over-max.txt')?.binary,
    },
    { added: 5243, binary: false },
  )
  assert.deepEqual(
    {
      added: byPath.get('07-binary-early.bin')?.added,
      binary: byPath.get('07-binary-early.bin')?.binary,
    },
    { added: 0, binary: true },
  )
  assert.deepEqual(
    {
      added: byPath.get('08-binary-edge.bin')?.added,
      binary: byPath.get('08-binary-edge.bin')?.binary,
    },
    { added: 0, binary: true },
  )
  assert.deepEqual(
    {
      added: byPath.get('09-nul-after-probe.txt')?.added,
      binary: byPath.get('09-nul-after-probe.txt')?.binary,
    },
    { added: 1, binary: false },
  )
})

test('working scope preserves exact ordering under concurrency and truncates at 500 allowed files', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-working-500-')
  const outsideDir = makeTempDir(t, 'sa-git-working-outside-')
  initRepo(repoDir)

  writeFileSync(join(outsideDir, 'secret.txt'), 'nope\n')
  writeFileSync(join(repoDir, '.env'), 'SECRET=1\n')
  symlinkSync(join(outsideDir, 'secret.txt'), join(repoDir, 'aaa-escape.txt'))

  const expectedPaths: string[] = []
  for (let i = 0; i < 505; i++) {
    const name = `file-${String(i).padStart(3, '0')}.txt`
    expectedPaths.push(name)
    writeFileSync(join(repoDir, name), `line 1\nline ${(i % 5) + 2}\n`)
  }

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status))
  assert.equal(status.truncated, true)
  assert.equal(status.files.length, 500)
  assert.deepEqual(
    status.files.map((f) => f.path),
    expectedPaths.slice(0, 500),
  )
  assert.equal(status.totalAdded, 1000)

  // Remove the extra 5 files so exactly 500 allowed files remain (disallowed files sort before them)
  for (let i = 500; i < 505; i++) {
    unlinkSync(join(repoDir, `file-${String(i).padStart(3, '0')}.txt`))
  }
  const exactStatus = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in exactStatus))
  assert.equal(exactStatus.truncated, false)
  assert.equal(exactStatus.files.length, 500)
  assert.deepEqual(
    exactStatus.files.map((f) => f.path),
    expectedPaths.slice(0, 500),
  )
})

test('base scope preserves exact ordering under concurrency and truncates at 500 allowed files', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-base-500-')
  const outsideDir = makeTempDir(t, 'sa-git-base-outside-')
  initRepo(repoDir)

  git(repoDir, ['checkout', '-b', 'feat/base-trunc'])
  writeFileSync(join(outsideDir, 'secret.txt'), 'nope\n')
  writeFileSync(join(repoDir, '.env'), 'SECRET=1\n')
  symlinkSync(join(outsideDir, 'secret.txt'), join(repoDir, 'aaa-escape.txt'))

  const expectedPaths: string[] = []
  for (let i = 0; i < 520; i++) {
    const name = `base-${String(i).padStart(3, '0')}.txt`
    expectedPaths.push(name)
    writeFileSync(join(repoDir, name), `row 1\nrow 2\n`)
  }
  git(repoDir, ['add', '.'])
  git(repoDir, ['commit', '-m', 'add 520 files plus guarded entries'])

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({
    path: repoDir,
    scope: 'base',
    baseRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in status))
  assert.equal(status.truncated, true)
  assert.equal(status.files.length, 500)
  assert.deepEqual(
    status.files.map((f) => f.path),
    expectedPaths.slice(0, 500),
  )
  assert.equal(status.totalAdded, 1000)

  // Drop 20 allowed files so exactly 500 allowed files + 2 disallowed files remain
  for (let i = 500; i < 520; i++) {
    unlinkSync(join(repoDir, `base-${String(i).padStart(3, '0')}.txt`))
  }
  git(repoDir, ['add', '-A'])
  git(repoDir, ['commit', '-m', 'trim to 500 allowed files'])

  const exactStatus = await getGitStatus({
    path: repoDir,
    scope: 'base',
    baseRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in exactStatus))
  assert.equal(exactStatus.truncated, false)
  assert.equal(exactStatus.files.length, 500)
  assert.deepEqual(
    exactStatus.files.map((f) => f.path),
    expectedPaths.slice(0, 500),
  )
})

test('resolveBaseRef preserves candidate precedence when probing refs concurrently', async (t) => {
  const remoteDir = makeTempDir(t, 'sa-git-prec-remote-')
  git(remoteDir, ['init', '--bare', '-b', 'main'])

  const repoDir = makeTempDir(t, 'sa-git-prec-repo-')
  initRepo(repoDir)
  git(repoDir, ['remote', 'add', 'origin', remoteDir])
  git(repoDir, ['push', '-u', 'origin', 'main'])

  git(repoDir, ['checkout', '-b', 'feat/prec'])
  writeFileSync(join(repoDir, 'a.txt'), 'a\n')
  git(repoDir, ['add', 'a.txt'])
  git(repoDir, ['commit', '-m', 'commit 1'])
  writeFileSync(join(repoDir, 'b.txt'), 'b\n')
  git(repoDir, ['add', 'b.txt'])
  git(repoDir, ['commit', '-m', 'commit 2'])

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // Both origin/main, main, and HEAD~1 exist -> origin/main wins
  const withRemote = await getGitStatus({
    path: repoDir,
    scope: 'base',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in withRemote))
  assert.equal(withRemote.baseRef, 'origin/main')
  assert.deepEqual(
    withRemote.files.map((f) => f.path),
    ['a.txt', 'b.txt'],
  )

  // Remove origin remote -> main wins over HEAD~1
  git(repoDir, ['remote', 'remove', 'origin'])
  const localOnly = await getGitStatus({
    path: repoDir,
    scope: 'base',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in localOnly))
  assert.equal(localOnly.baseRef, 'main')
  assert.deepEqual(
    localOnly.files.map((f) => f.path),
    ['a.txt', 'b.txt'],
  )
})

test('working scope tolerates untracked nested git repos, symlinks, and FIFO symlinks without crashing or hanging', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-nonregular-')
  initRepo(repoDir)

  // Normal untracked file for baseline verification
  writeFileSync(join(repoDir, 'regular.txt'), 'line 1\nline 2\n')

  // Untracked nested Git repository (reported as `?? nested-repo/` by git status)
  const nestedRepoDir = join(repoDir, 'nested-repo')
  mkdirSync(nestedRepoDir, { recursive: true })
  initRepo(nestedRepoDir)

  // Untracked in-repo symlink to a regular file
  symlinkSync(join(repoDir, 'README.md'), join(repoDir, 'link-to-readme.txt'))

  // On POSIX, create a FIFO and an untracked symlink pointing to it
  const hasFifo = process.platform !== 'win32'
  if (hasFifo) {
    const fifoPath = join(repoDir, 'pipe.fifo')
    execFileSync('mkfifo', [fifoPath], { stdio: 'pipe' })
    symlinkSync(fifoPath, join(repoDir, 'fifo-link'))
  }

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status), `unexpected error: ${'error' in status ? status.error : ''}`)

  const byPath = new Map(status.files.map((f) => [f.path, f]))
  assert.equal(byPath.get('regular.txt')?.status, '?')
  assert.equal(byPath.get('regular.txt')?.added, 2)
  assert.equal(byPath.get('regular.txt')?.binary, false)

  assert.equal(byPath.get('nested-repo/')?.status, '?')
  assert.equal(byPath.get('nested-repo/')?.added, 0)
  assert.equal(byPath.get('nested-repo/')?.binary, false)

  assert.equal(byPath.get('link-to-readme.txt')?.status, '?')
  assert.equal(byPath.get('link-to-readme.txt')?.added, 0)
  assert.equal(byPath.get('link-to-readme.txt')?.binary, false)

  if (hasFifo) {
    assert.equal(byPath.get('fifo-link')?.status, '?')
    assert.equal(byPath.get('fifo-link')?.added, 0)
    assert.equal(byPath.get('fifo-link')?.binary, false)
  }
})

test('working scope does not set truncated when disallowed files sort after the 500th allowed file (same-batch and next-batch)', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-working-500-tail-')
  const outsideDir = makeTempDir(t, 'sa-git-working-500-tail-outside-')
  initRepo(repoDir)

  writeFileSync(join(outsideDir, 'secret.txt'), 'nope\n')

  const expectedPaths: string[] = []
  for (let i = 0; i < 500; i++) {
    const name = `file-${String(i).padStart(3, '0')}.txt`
    expectedPaths.push(name)
    writeFileSync(join(repoDir, name), 'ok\n')
  }

  // Disallowed entries sorting AFTER file-499.txt (same batch: indices 500, 501 in batch 496..511)
  mkdirSync(join(repoDir, 'zzz'), { recursive: true })
  writeFileSync(join(repoDir, 'zzz', '.env'), 'SECRET=tail\n')
  symlinkSync(join(outsideDir, 'secret.txt'), join(repoDir, 'zzz-escape.txt'))

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const sameBatchStatus = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in sameBatchStatus))
  assert.equal(sameBatchStatus.truncated, false)
  assert.equal(sameBatchStatus.files.length, 500)
  assert.deepEqual(
    sameBatchStatus.files.map((f) => f.path),
    expectedPaths,
  )

  // Pad with 12 disallowed entries sorting BEFORE file-000.txt so file-499.txt lands at index 511
  // (exact end of batch 496..511) and zzz-escape.txt / zzz/.env land in the NEXT batch (512..527).
  for (let i = 0; i < 12; i++) {
    symlinkSync(
      join(outsideDir, 'secret.txt'),
      join(repoDir, `aaa-escape-${String(i).padStart(2, '0')}.txt`),
    )
  }
  const nextBatchStatus = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in nextBatchStatus))
  assert.equal(nextBatchStatus.truncated, false)
  assert.equal(nextBatchStatus.files.length, 500)
  assert.deepEqual(
    nextBatchStatus.files.map((f) => f.path),
    expectedPaths,
  )

  // Adding a 501st allowed file after the trailing disallowed entries flips truncated to true
  writeFileSync(join(repoDir, 'zzz-extra.txt'), 'allowed 501st\n')
  const truncatedStatus = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in truncatedStatus))
  assert.equal(truncatedStatus.truncated, true)
  assert.equal(truncatedStatus.files.length, 500)
  assert.deepEqual(
    truncatedStatus.files.map((f) => f.path),
    expectedPaths,
  )
})

test('compare scope supports three-dot vs two-dot while checked out on a third dirty branch', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-compare-')
  initRepo(repoDir)
  writeFileSync(join(repoDir, 'old_name.txt'), 'rename body\nline 2\nline 3\n')
  git(repoDir, ['add', 'old_name.txt'])
  git(repoDir, ['commit', '-m', 'add old_name'])

  // Diverge main with a commit touching main_only.txt
  writeFileSync(join(repoDir, 'main_only.txt'), 'only on main\n')
  git(repoDir, ['add', 'main_only.txt'])
  git(repoDir, ['commit', '-m', 'main diverges'])

  // Create feat-a from the common ancestor before main diverged (HEAD~1)
  git(repoDir, ['checkout', '-b', 'feat-a', 'HEAD~1'])
  writeFileSync(join(repoDir, 'feat.ts'), 'export const feat = 42\n')
  writeFileSync(join(repoDir, 'README.md'), 'line 1\nline 2 feat-a\nline 3\n')
  unlinkSync(join(repoDir, 'remove_me.txt'))
  git(repoDir, ['mv', 'old_name.txt', 'new_name.txt'])
  git(repoDir, ['add', '-A'])
  git(repoDir, ['commit', '-m', 'feat-a changes'])

  // Checkout a third branch with unrelated state and dirty working tree
  git(repoDir, ['checkout', '-b', 'other', 'main'])
  writeFileSync(join(repoDir, 'other_dirty.txt'), 'dirty\n')

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // 1. three-dot (default) includes only feat-a changes, excludes main_only.txt
  const threeDot = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'feat-a',
    targetRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in threeDot), 'error' in threeDot ? threeDot.error : '')
  assert.equal(threeDot.scope, 'compare')
  assert.equal(threeDot.compareMode, 'three-dot')
  assert.equal(threeDot.checkedOutBranch, 'other')
  assert.equal(threeDot.sourceRef, 'feat-a')
  assert.equal(threeDot.targetRef, 'main')
  assert.ok(threeDot.mergeBase && threeDot.mergeBase.length >= 7)
  assert.equal(threeDot.workingTreeDirty, true)
  assert.equal(threeDot.uncommittedCount, 1)

  // Clean working tree on feat-a reports uncommittedCount: 0 and workingTreeDirty: false
  unlinkSync(join(repoDir, 'other_dirty.txt'))
  const cleanCompare = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'feat-a',
    targetRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in cleanCompare))
  assert.equal(cleanCompare.workingTreeDirty, false)
  assert.equal(cleanCompare.uncommittedCount, 0)
  assert.ok(cleanCompare.files.length >= 4)

  // Base scope on clean committed branch reports uncommittedCount: 0 and workingTreeDirty: false
  git(repoDir, ['checkout', 'feat-a'])
  const baseStatus = await getGitStatus({
    path: repoDir,
    scope: 'base',
    baseRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in baseStatus))
  assert.equal(baseStatus.workingTreeDirty, false)
  assert.equal(baseStatus.uncommittedCount, 0)
  assert.ok(baseStatus.files.length >= 4)
  git(repoDir, ['checkout', 'other'])
  writeFileSync(join(repoDir, 'other_dirty.txt'), 'dirty\n')

  const byPath3 = new Map(threeDot.files.map((f) => [f.path, f]))
  assert.equal(byPath3.has('main_only.txt'), false)
  assert.equal(byPath3.get('feat.ts')?.status, 'A')
  assert.equal(byPath3.get('README.md')?.status, 'M')
  assert.equal(byPath3.get('remove_me.txt')?.status, 'D')
  assert.equal(byPath3.get('new_name.txt')?.status, 'R')
  assert.equal(byPath3.get('new_name.txt')?.oldPath, 'old_name.txt')

  // Single-file diffs succeed even though checked-out branch `other` lacks feat.ts / new_name.txt
  const addedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'feat.ts',
    scope: 'compare',
    sourceRef: 'feat-a',
    targetRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in addedDiff))
  assert.equal(addedDiff.status, 'A')
  assert.match(addedDiff.diff, /\+export const feat = 42/)

  const renamedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'new_name.txt',
    oldPath: 'old_name.txt',
    scope: 'compare',
    sourceRef: 'feat-a',
    targetRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in renamedDiff))
  assert.equal(renamedDiff.status, 'R')
  assert.equal(renamedDiff.oldPath, 'old_name.txt')

  const deletedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'remove_me.txt',
    scope: 'compare',
    sourceRef: 'feat-a',
    targetRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in deletedDiff))
  assert.equal(deletedDiff.status, 'D')
  assert.match(deletedDiff.diff, /-goodbye/)

  const modifiedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'README.md',
    scope: 'compare',
    sourceRef: 'feat-a',
    targetRef: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in modifiedDiff))
  assert.equal(modifiedDiff.status, 'M')
  assert.match(modifiedDiff.diff, /\+line 2 feat-a/)

  // 2. two-dot includes main_only.txt difference too and has null mergeBase
  const twoDot = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'feat-a',
    targetRef: 'main',
    compareMode: 'two-dot',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in twoDot))
  assert.equal(twoDot.compareMode, 'two-dot')
  assert.equal(twoDot.mergeBase, null)
  assert.ok(twoDot.files.some((f) => f.path === 'main_only.txt'))
})

test('compare scope validates missing/invalid refs and orphan history errors explicitly', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-compare-err-')
  initRepo(repoDir)
  git(repoDir, ['checkout', '--orphan', 'orphan-branch'])
  git(repoDir, ['rm', '-rf', '.'])
  writeFileSync(join(repoDir, 'orphan.txt'), 'unrelated\n')
  git(repoDir, ['add', 'orphan.txt'])
  git(repoDir, ['commit', '-m', 'orphan root'])
  git(repoDir, ['checkout', 'main'])

  const missingSrc = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'no-such-branch',
    targetRef: 'main',
  })
  assert.ok('error' in missingSrc)
  assert.equal(missingSrc.status, 400)
  assert.match(missingSrc.error, /sourceRef not found/)

  const missingDst = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'main',
    targetRef: 'no-such-target',
  })
  assert.ok('error' in missingDst)
  assert.equal(missingDst.status, 400)
  assert.match(missingDst.error, /targetRef not found/)

  const optRef = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: '--upload-pack=evil',
    targetRef: 'main',
  })
  assert.ok('error' in optRef)
  assert.equal(optRef.status, 400)

  const rangeRef = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'foo..bar',
    targetRef: 'main',
  })
  assert.ok('error' in rangeRef)
  assert.equal(rangeRef.status, 400)

  const orphanThreeDot = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'orphan-branch',
    targetRef: 'main',
    compareMode: 'three-dot',
  })
  assert.ok('error' in orphanThreeDot)
  assert.equal(orphanThreeDot.status, 400)
  assert.match(orphanThreeDot.error, /two-dot/)

  const orphanTwoDot = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'orphan-branch',
    targetRef: 'main',
    compareMode: 'two-dot',
  })
  assert.ok(!('error' in orphanTwoDot))
  assert.ok(orphanTwoDot.files.some((f) => f.path === 'orphan.txt'))
})

test('listGitRefs lists local and remote branches, excludes origin/HEAD, filters, and truncates', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-refs-')
  initRepo(repoDir)
  git(repoDir, ['checkout', '-b', 'feat/alpha'])
  git(repoDir, ['checkout', '-b', 'feat/beta'])
  git(repoDir, ['checkout', 'main'])
  const headSha = execFileSync('git', ['rev-parse', 'HEAD'], {
    cwd: repoDir,
    encoding: 'utf8',
  }).trim()
  git(repoDir, ['update-ref', 'refs/remotes/origin/main', headSha])
  git(repoDir, ['update-ref', 'refs/remotes/origin/feat/remote-one', headSha])
  git(repoDir, ['symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main'])

  const all = await listGitRefs({ path: repoDir })
  assert.ok(!('error' in all))
  assert.equal(all.isGitRepo, true)
  assert.equal(all.currentBranch, 'main')
  assert.equal(all.defaultBaseRef, 'origin/main')
  assert.ok(all.localBranches.includes('main'))
  assert.ok(all.localBranches.includes('feat/alpha'))
  assert.ok(all.localBranches.includes('feat/beta'))
  assert.ok(all.remoteBranches.includes('origin/main'))
  assert.ok(all.remoteBranches.includes('origin/feat/remote-one'))
  assert.equal(all.remoteBranches.includes('origin/HEAD'), false)
  assert.equal(all.truncated, false)

  const filtered = await listGitRefs({ path: repoDir, query: 'feat/' })
  assert.ok(!('error' in filtered))
  assert.deepEqual(filtered.localBranches.sort(), ['feat/alpha', 'feat/beta'])
  assert.deepEqual(filtered.remoteBranches, ['origin/feat/remote-one'])

  const limited = await listGitRefs({ path: repoDir, limit: 2 })
  assert.ok(!('error' in limited))
  assert.equal(limited.localBranches.length + limited.remoteBranches.length, 2)
  assert.equal(limited.truncated, true)
})

test('extraAllowedRoots grants non-admin access to authorized external repo while blocking sensitive files', async (t) => {
  const externalRepo = makeTempDir(t, 'sa-git-ext-auth-')
  initRepo(externalRepo)
  writeFileSync(join(externalRepo, '.env'), 'SECRET=1\n')
  writeFileSync(join(externalRepo, 'cert.pem'), 'PEMDATA\n')
  git(externalRepo, ['checkout', '-b', 'feat/ext'])
  writeFileSync(join(externalRepo, 'app.ts'), 'export const ok = true\n')
  git(externalRepo, ['add', '.'])
  git(externalRepo, ['commit', '-m', 'ext commit'])
  git(externalRepo, ['checkout', 'main'])
  writeFileSync(join(externalRepo, '.env'), 'SECRET=2\n')

  const denied = await getGitStatus({
    path: externalRepo,
    projects: [],
    allowHostPaths: false,
  })
  assert.ok('error' in denied)
  assert.equal(denied.status, 403)
  assert.equal(denied.code, 'CUSTOM_PATH_FORBIDDEN')

  const refs = await listGitRefs({
    path: externalRepo,
    projects: [],
    allowHostPaths: false,
    extraAllowedRoots: [externalRepo],
  })
  assert.ok(!('error' in refs))
  assert.ok(refs.localBranches.includes('feat/ext'))

  const workingStatus = await getGitStatus({
    path: externalRepo,
    scope: 'working',
    projects: [],
    allowHostPaths: false,
    extraAllowedRoots: [externalRepo],
  })
  assert.ok(!('error' in workingStatus))
  assert.equal(
    workingStatus.files.some((f) => f.path === '.env' || f.path === 'cert.pem'),
    false,
  )

  const compareStatus = await getGitStatus({
    path: externalRepo,
    scope: 'compare',
    sourceRef: 'feat/ext',
    targetRef: 'main',
    projects: [],
    allowHostPaths: false,
    extraAllowedRoots: [externalRepo],
  })
  assert.ok(!('error' in compareStatus))
  assert.equal(
    compareStatus.files.some((f) => f.path === 'app.ts'),
    true,
  )
  assert.equal(
    compareStatus.files.some((f) => f.path === '.env' || f.path === 'cert.pem'),
    false,
  )

  const envDiff = await getGitFileDiff({
    path: externalRepo,
    filePath: '.env',
    scope: 'compare',
    sourceRef: 'feat/ext',
    targetRef: 'main',
    projects: [],
    allowHostPaths: false,
    extraAllowedRoots: [externalRepo],
  })
  assert.ok('error' in envDiff)
  assert.equal(envDiff.status, 403)
  assert.equal(envDiff.code, 'SENSITIVE_FILE_BLOCKED')

  const pemDiff = await getGitFileDiff({
    path: externalRepo,
    filePath: 'cert.pem',
    scope: 'working',
    projects: [],
    allowHostPaths: false,
    extraAllowedRoots: [externalRepo],
  })
  assert.ok('error' in pemDiff)
  assert.equal(pemDiff.status, 403)
  assert.equal(pemDiff.code, 'SENSITIVE_FILE_BLOCKED')
})

test('verifyGitDiffTargetsSync normalizes subdirectories to repo root, deduplicates, and rejects invalid dirs', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-verify-')
  initRepo(repoDir)
  const subDir = join(repoDir, 'packages', 'sub')
  mkdirSync(subDir, { recursive: true })
  const nonGit = makeTempDir(t, 'sa-git-nongit-')
  const realRoot = realpathSync(repoDir)

  const res = verifyGitDiffTargetsSync([
    { repoPath: subDir, scope: 'compare', sourceRef: 'feat', targetRef: 'main', label: 'Sub' },
    { repoPath: repoDir, scope: 'compare', sourceRef: 'feat', targetRef: 'main', label: 'Dup' },
    { repoPath: nonGit, scope: 'working' },
    { repoPath: join(nonGit, 'missing-dir'), scope: 'working' },
  ])
  assert.equal(res.verified.length, 1)
  assert.equal(res.verified[0].repoPath, realRoot)
  assert.equal(res.verified[0].scope, 'compare')
  assert.equal(res.errors.length, 2)
})

function withGitSpawnRecorder<T>(
  t: test.TestContext,
  fn: (record: <R>(run: () => Promise<R>) => Promise<{ result: R; calls: string[] }>) => Promise<T>,
): Promise<T> {
  if (process.platform === 'win32') {
    return fn(async (run) => ({ result: await run(), calls: [] }))
  }
  const realGit = execFileSync('which', ['git'], { encoding: 'utf8' }).trim()
  const wrapDir = makeTempDir(t, 'sa-git-wrap-')
  const logFile = join(wrapDir, 'git.log')
  const wrapBin = join(wrapDir, 'git')
  writeFileSync(wrapBin, `#!/bin/sh\nprintf "%s\\n" "$*" >> "${logFile}"\nexec "${realGit}" "$@"\n`)
  chmodSync(wrapBin, 0o755)

  const origPath = process.env.PATH ?? ''
  return fn(async (run) => {
    writeFileSync(logFile, '')
    process.env.PATH = `${wrapDir}:${origPath}`
    try {
      const result = await run()
      const calls = readFileSync(logFile, 'utf8')
        .split('\n')
        .map((line) => line.trim())
        .filter(Boolean)
      return { result, calls }
    } finally {
      process.env.PATH = origPath
    }
  })
}

test('getGitStatus and getGitFileDiff stay within subprocess spawn budgets and avoid redundant probes', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-spawns-')
  initRepo(repoDir)

  git(repoDir, ['checkout', '-b', 'feat/spawns'])
  writeFileSync(join(repoDir, 'added.ts'), 'export const v = 1\n')
  writeFileSync(join(repoDir, 'README.md'), 'line 1\nline 2 feat\nline 3\n')
  git(repoDir, ['add', '.'])
  git(repoDir, ['commit', '-m', 'feat commit'])

  // Add working-tree modification + untracked file
  writeFileSync(join(repoDir, 'README.md'), 'line 1\nline 2 dirty\nline 3\n')
  writeFileSync(join(repoDir, 'scratch.txt'), 'untracked\n')

  await withGitSpawnRecorder(t, async (record) => {
    const workingStatus = await record(() => getGitStatus({ path: repoDir, scope: 'working' }))
    assert.ok(!('error' in workingStatus.result))
    assert.ok(
      workingStatus.calls.length <= 4,
      `working status expected <= 4 spawns, got ${workingStatus.calls.length}: ${workingStatus.calls.join(' | ')}`,
    )
    assert.ok(workingStatus.calls.every((c) => c.startsWith('--no-optional-locks ')))
    assert.ok(workingStatus.calls.some((c) => c.includes('status') && c.includes('-uall')))

    const baseExplicit = await record(() =>
      getGitStatus({ path: repoDir, scope: 'base', baseRef: 'main' }),
    )
    assert.ok(!('error' in baseExplicit.result))
    assert.ok(
      baseExplicit.calls.length <= 4,
      `base explicit expected <= 4 spawns, got ${baseExplicit.calls.length}`,
    )
    assert.ok(baseExplicit.calls.some((c) => c.includes('status') && c.includes('-unormal')))
    assert.ok(!baseExplicit.calls.some((c) => c.includes('-uall')))

    const baseAuto = await record(() => getGitStatus({ path: repoDir, scope: 'base' }))
    assert.ok(!('error' in baseAuto.result))
    assert.equal(baseAuto.result.baseRef, 'main')
    assert.ok(
      baseAuto.calls.length <= 4,
      `base auto expected <= 4 spawns, got ${baseAuto.calls.length}`,
    )
    assert.equal(
      baseAuto.calls.filter((c) => c.includes('for-each-ref')).length,
      1,
      'auto-detect base ref should use a single for-each-ref call',
    )
    assert.ok(!baseAuto.calls.some((c) => c.includes('-uall')))

    const compareExplicit = await record(() =>
      getGitStatus({
        path: repoDir,
        scope: 'compare',
        sourceRef: 'feat/spawns',
        targetRef: 'main',
      }),
    )
    assert.ok(!('error' in compareExplicit.result))
    assert.ok(
      compareExplicit.calls.length <= 4,
      `compare explicit expected <= 4 spawns, got ${compareExplicit.calls.length}`,
    )
    assert.ok(!compareExplicit.calls.some((c) => c.includes('rev-parse --verify HEAD')))
    assert.ok(compareExplicit.calls.some((c) => c.includes('status') && c.includes('-unormal')))
    assert.ok(!compareExplicit.calls.some((c) => c.includes('-uall')))

    const compareAuto = await record(() =>
      getGitStatus({ path: repoDir, scope: 'compare', sourceRef: 'feat/spawns' }),
    )
    assert.ok(!('error' in compareAuto.result))
    assert.equal(compareAuto.result.targetRef, 'main')
    assert.ok(
      compareAuto.calls.length <= 4,
      `compare auto expected <= 4 spawns, got ${compareAuto.calls.length}`,
    )
    assert.equal(compareAuto.calls.filter((c) => c.includes('for-each-ref')).length, 1)
    assert.ok(!compareAuto.calls.some((c) => c.includes('rev-parse --verify HEAD')))
    assert.ok(!compareAuto.calls.some((c) => c.includes('-uall')))

    const diffWorkingTracked = await record(() =>
      getGitFileDiff({ path: repoDir, filePath: 'README.md', scope: 'working' }),
    )
    assert.ok(!('error' in diffWorkingTracked.result))
    assert.ok(
      diffWorkingTracked.calls.length <= 2,
      `working tracked diff expected <= 2 spawns, got ${diffWorkingTracked.calls.length}`,
    )
    assert.ok(!diffWorkingTracked.calls.some((c) => c.includes('rev-parse --verify HEAD')))

    const diffWorkingUntracked = await record(() =>
      getGitFileDiff({ path: repoDir, filePath: 'scratch.txt', scope: 'working' }),
    )
    assert.ok(!('error' in diffWorkingUntracked.result))
    assert.equal(diffWorkingUntracked.result.status, '?')
    assert.ok(
      diffWorkingUntracked.calls.length <= 1,
      `working untracked diff expected <= 1 spawn, got ${diffWorkingUntracked.calls.length}`,
    )

    const diffBaseExplicit = await record(() =>
      getGitFileDiff({ path: repoDir, filePath: 'added.ts', scope: 'base', baseRef: 'main' }),
    )
    assert.ok(!('error' in diffBaseExplicit.result))
    assert.equal(diffBaseExplicit.result.status, 'A')
    assert.ok(
      diffBaseExplicit.calls.length <= 3,
      `base explicit diff expected <= 3 spawns, got ${diffBaseExplicit.calls.length}`,
    )
    assert.ok(!diffBaseExplicit.calls.some((c) => c.includes('--name-status')))

    const diffBaseAuto = await record(() =>
      getGitFileDiff({ path: repoDir, filePath: 'added.ts', scope: 'base' }),
    )
    assert.ok(!('error' in diffBaseAuto.result))
    assert.equal(diffBaseAuto.result.status, 'A')
    assert.ok(
      diffBaseAuto.calls.length <= 3,
      `base auto diff expected <= 3 spawns, got ${diffBaseAuto.calls.length}`,
    )
    assert.ok(!diffBaseAuto.calls.some((c) => c.includes('--name-status')))

    const diffCompareAuto = await record(() =>
      getGitFileDiff({
        path: repoDir,
        filePath: 'added.ts',
        scope: 'compare',
        sourceRef: 'feat/spawns',
      }),
    )
    assert.ok(!('error' in diffCompareAuto.result))
    assert.equal(diffCompareAuto.result.status, 'A')
    assert.ok(
      diffCompareAuto.calls.length <= 3,
      `compare auto diff expected <= 3 spawns, got ${diffCompareAuto.calls.length}`,
    )
    assert.ok(!diffCompareAuto.calls.some((c) => c.includes('--name-status')))
  })
})

test('compare and base scopes use -unormal for nested untracked directories while working scope expands individual files', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-unormal-')
  initRepo(repoDir)

  git(repoDir, ['checkout', '-b', 'feat/unormal'])
  writeFileSync(join(repoDir, 'feature.ts'), 'export const ok = true\n')
  git(repoDir, ['add', 'feature.ts'])
  git(repoDir, ['commit', '-m', 'add feature'])

  // Create a nested untracked directory with 200 files
  const nestedDir = join(repoDir, 'build-artifacts', 'chunks')
  mkdirSync(nestedDir, { recursive: true })
  for (let i = 0; i < 200; i++) {
    writeFileSync(join(nestedDir, `chunk-${String(i).padStart(3, '0')}.js`), `// ${i}\n`)
  }

  const compareStatus = await getGitStatus({
    path: repoDir,
    scope: 'compare',
    sourceRef: 'feat/unormal',
    targetRef: 'main',
  })
  assert.ok(!('error' in compareStatus))
  assert.equal(compareStatus.workingTreeDirty, true)
  // -unormal collapses the entire untracked directory into 1 porcelain entry
  assert.equal(compareStatus.uncommittedCount, 1)

  const baseStatus = await getGitStatus({
    path: repoDir,
    scope: 'base',
    baseRef: 'main',
  })
  assert.ok(!('error' in baseStatus))
  assert.equal(baseStatus.workingTreeDirty, true)
  assert.equal(baseStatus.uncommittedCount, 1)

  // working scope still expands individual untracked files via -uall
  const workingStatus = await getGitStatus({
    path: repoDir,
    scope: 'working',
  })
  assert.ok(!('error' in workingStatus))
  assert.equal(workingStatus.files.length, 200)
  assert.equal(workingStatus.files[0].path, 'build-artifacts/chunks/chunk-000.js')
  assert.equal(workingStatus.files[0].status, '?')
})

test('getGitFileDiff derives status and oldPath from unified diff headers for empty, binary, and renamed files', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-diff-meta-')
  initRepo(repoDir)
  writeFileSync(join(repoDir, 'orig.txt'), 'alpha\nbeta\ngamma\ndelta\n')
  git(repoDir, ['add', 'orig.txt'])
  git(repoDir, ['commit', '-m', 'seed orig'])

  git(repoDir, ['checkout', '-b', 'feat/meta'])
  writeFileSync(join(repoDir, 'empty.txt'), '')
  writeFileSync(join(repoDir, 'added.bin'), Buffer.from([0x00, 0x01, 0x02, 0x03]))
  git(repoDir, ['mv', 'orig.txt', 'renamed.txt'])
  writeFileSync(join(repoDir, 'renamed.txt'), 'alpha\nbeta\ngamma\ndelta\nepsilon\n')
  unlinkSync(join(repoDir, 'remove_me.txt'))
  git(repoDir, ['add', '-A'])
  git(repoDir, ['commit', '-m', 'meta changes'])

  const emptyDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'empty.txt',
    scope: 'compare',
    sourceRef: 'feat/meta',
    targetRef: 'main',
  })
  assert.ok(!('error' in emptyDiff))
  assert.equal(emptyDiff.status, 'A')

  const binDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'added.bin',
    scope: 'compare',
    sourceRef: 'feat/meta',
    targetRef: 'main',
  })
  assert.ok(!('error' in binDiff))
  assert.equal(binDiff.status, 'A')
  assert.equal(binDiff.binary, true)

  const renamedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'renamed.txt',
    oldPath: 'orig.txt',
    scope: 'base',
    baseRef: 'main',
  })
  assert.ok(!('error' in renamedDiff))
  assert.equal(renamedDiff.status, 'R')
  assert.equal(renamedDiff.oldPath, 'orig.txt')

  const deletedDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'remove_me.txt',
    scope: 'base',
    baseRef: 'main',
  })
  assert.ok(!('error' in deletedDiff))
  assert.equal(deletedDiff.status, 'D')
})

test('getGitStatus and getGitFileDiff handle detached HEAD and unborn repositories cleanly', async (t) => {
  // Unborn repo (0 commits)
  const unbornDir = makeTempDir(t, 'sa-git-unborn-')
  git(unbornDir, ['init', '-b', 'main'])
  writeFileSync(join(unbornDir, 'first.ts'), 'export const first = true\n')
  git(unbornDir, ['add', 'first.ts'])

  const unbornWorking = await getGitStatus({ path: unbornDir, scope: 'working' })
  assert.ok(!('error' in unbornWorking))
  assert.equal(unbornWorking.branch, 'main')
  assert.equal(unbornWorking.files.length, 1)
  assert.equal(unbornWorking.files[0].status, 'A')
  assert.equal(unbornWorking.files[0].added, 1)

  const unbornDiff = await getGitFileDiff({
    path: unbornDir,
    filePath: 'first.ts',
    scope: 'working',
  })
  assert.ok(!('error' in unbornDiff))
  assert.equal(unbornDiff.status, 'A')
  assert.match(unbornDiff.diff, /\+export const first = true/)

  const unbornBase = await getGitStatus({ path: unbornDir, scope: 'base' })
  assert.ok(!('error' in unbornBase))
  assert.equal(unbornBase.branch, 'main')
  assert.equal(unbornBase.baseRef, null)
  assert.deepEqual(unbornBase.files, [])

  // Detached HEAD
  const detachedDir = makeTempDir(t, 'sa-git-detached-')
  initRepo(detachedDir)
  git(detachedDir, ['checkout', '--detach', 'HEAD'])
  const detachedStatus = await getGitStatus({ path: detachedDir, scope: 'working' })
  assert.ok(!('error' in detachedStatus))
  assert.match(detachedStatus.branch ?? '', /^HEAD \([0-9a-f]+\)$/)
})

test('listGitCommits lists commits in reverse chronological order, supports query and limit/truncated, and handles unborn/non-git dirs', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-commits-')
  initRepo(repoDir)

  writeFileSync(join(repoDir, 'a.ts'), 'export const a = 1\n')
  git(repoDir, ['add', 'a.ts'])
  git(repoDir, ['commit', '-m', 'feat: add alpha module'])

  writeFileSync(join(repoDir, 'b.ts'), 'export const b = 2\n')
  git(repoDir, ['add', 'b.ts'])
  git(repoDir, ['commit', '-m', 'fix: repair beta edge case'])

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const all = await listGitCommits({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in all))
  assert.equal(all.isGitRepo, true)
  assert.equal(all.truncated, false)
  assert.equal(all.commits.length, 3)
  assert.equal(all.commits[0].subject, 'fix: repair beta edge case')
  assert.equal(all.commits[1].subject, 'feat: add alpha module')
  assert.equal(all.commits[2].parentCount, 0)
  assert.ok(all.commits[0].sha.length >= 40)
  assert.ok(all.commits[0].shortSha.length >= 7)
  assert.equal(all.commits[0].authorName, 'Test User')
  assert.ok(all.commits[0].committedAt > 0)

  // Query filter by message
  const filteredByMsg = await listGitCommits({
    path: repoDir,
    query: 'alpha',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in filteredByMsg))
  assert.equal(filteredByMsg.commits.length, 1)
  assert.equal(filteredByMsg.commits[0].subject, 'feat: add alpha module')

  // Query filter by short SHA
  const targetShortSha = all.commits[1].shortSha
  const filteredBySha = await listGitCommits({
    path: repoDir,
    query: targetShortSha,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in filteredBySha))
  assert.equal(filteredBySha.commits.length, 1)
  assert.equal(filteredBySha.commits[0].sha, all.commits[1].sha)

  // Limit + truncated flag
  const limited = await listGitCommits({
    path: repoDir,
    limit: 2,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in limited))
  assert.equal(limited.commits.length, 2)
  assert.equal(limited.truncated, true)

  // Non-git directory
  const nonGitDir = makeTempDir(t, 'sa-git-commits-nongit-')
  const nonGit = await listGitCommits({ path: nonGitDir })
  assert.ok(!('error' in nonGit))
  assert.equal(nonGit.isGitRepo, false)
  assert.deepEqual(nonGit.commits, [])

  // Unborn repo (0 commits)
  const unbornDir = makeTempDir(t, 'sa-git-commits-unborn-')
  git(unbornDir, ['init', '-b', 'main'])
  const unborn = await listGitCommits({ path: unbornDir })
  assert.ok(!('error' in unborn))
  assert.equal(unborn.isGitRepo, true)
  assert.deepEqual(unborn.commits, [])

  // Non-finite limits fall back safely to default limit
  const nanLimit = await listGitCommits({
    path: repoDir,
    limit: Number.NaN,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in nanLimit))
  assert.equal(nanLimit.commits.length, 3)

  const infLimit = await listGitCommits({
    path: repoDir,
    limit: Number.POSITIVE_INFINITY,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in infLimit))
  assert.equal(infLimit.commits.length, 3)

  // Branch name matching an existing file path does not trigger git log ambiguity
  git(repoDir, ['checkout', '-b', 'a.ts'])
  const sameAsPath = await listGitCommits({
    path: repoDir,
    sourceRef: 'a.ts',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in sameAsPath))
  assert.equal(sameAsPath.commits.length, 3)
})

test('getGitStatus and getGitFileDiff with commitSha handle normal, root, and merge commits plus invalid SHAs', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-commit-filter-')
  initRepo(repoDir)
  const rootSha = execFileSync('git', ['rev-parse', 'HEAD'], {
    cwd: repoDir,
    encoding: 'utf8',
  }).trim()

  // Commit 2 on main
  writeFileSync(join(repoDir, 'main-only.txt'), 'main line\n')
  git(repoDir, ['add', 'main-only.txt'])
  git(repoDir, ['commit', '-m', 'main commit'])
  const mainCommitSha = execFileSync('git', ['rev-parse', 'HEAD'], {
    cwd: repoDir,
    encoding: 'utf8',
  }).trim()

  // Side branch from root for a real merge commit
  git(repoDir, ['checkout', '-b', 'feat/side', rootSha])
  writeFileSync(join(repoDir, 'side-only.txt'), 'side line 1\nside line 2\n')
  git(repoDir, ['add', 'side-only.txt'])
  git(repoDir, ['commit', '-m', 'side branch commit'])

  git(repoDir, ['checkout', 'main'])
  git(repoDir, ['merge', '--no-ff', 'feat/side', '-m', 'merge feat/side'])
  const mergeSha = execFileSync('git', ['rev-parse', 'HEAD'], {
    cwd: repoDir,
    encoding: 'utf8',
  }).trim()

  // Add an uncommitted working-tree change that should NOT appear when filtering by commitSha
  writeFileSync(join(repoDir, 'dirty.txt'), 'uncommitted\n')

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // 1. Normal commit
  const normalStatus = await getGitStatus({
    path: repoDir,
    commitSha: mainCommitSha,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in normalStatus))
  assert.equal(normalStatus.commitSha, mainCommitSha)
  assert.deepEqual(
    normalStatus.files.map((f) => f.path),
    ['main-only.txt'],
  )

  const normalDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'main-only.txt',
    commitSha: mainCommitSha,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in normalDiff))
  assert.equal(normalDiff.commitSha, mainCommitSha)
  assert.match(normalDiff.diff, /\+main line/)

  // 2. Root commit (parentCount === 0, diffed against empty tree)
  const rootStatus = await getGitStatus({
    path: repoDir,
    commitSha: rootSha,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in rootStatus))
  assert.equal(rootStatus.commitSha, rootSha)
  assert.ok(rootStatus.files.length >= 1)

  const rootFilePath = rootStatus.files[0].path
  const rootDiff = await getGitFileDiff({
    path: repoDir,
    filePath: rootFilePath,
    commitSha: rootSha,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in rootDiff))
  assert.equal(rootDiff.commitSha, rootSha)
  assert.equal(rootDiff.status, 'A')

  // 3. Merge commit (diffed against first parent ^1 -> includes side-only.txt)
  const mergeStatus = await getGitStatus({
    path: repoDir,
    commitSha: mergeSha,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in mergeStatus))
  assert.equal(mergeStatus.commitSha, mergeSha)
  assert.deepEqual(
    mergeStatus.files.map((f) => f.path),
    ['side-only.txt'],
  )

  const mergeDiff = await getGitFileDiff({
    path: repoDir,
    filePath: 'side-only.txt',
    commitSha: mergeSha,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in mergeDiff))
  assert.match(mergeDiff.diff, /\+side line 1/)

  // 4. Invalid / unknown commitSha returns error
  const invalidStatus = await getGitStatus({
    path: repoDir,
    commitSha: '--bad-flag',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in invalidStatus)
  assert.equal(invalidStatus.status, 400)

  const missingStatus = await getGitStatus({
    path: repoDir,
    commitSha: 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in missingStatus)
  assert.equal(missingStatus.status, 400)
})

test('cleanGitDiffTarget and diffTargetDedupeKey preserve valid commitSha and reject invalid commitSha', () => {
  const valid = cleanGitDiffTarget({
    repoPath: '/tmp/repo',
    scope: 'working',
    commitSha: 'a8f3d1c',
  })
  assert.ok(valid)
  assert.equal(valid.commitSha, 'a8f3d1c')
  assert.notEqual(
    diffTargetDedupeKey(valid),
    diffTargetDedupeKey({ repoPath: '/tmp/repo', scope: 'working' }),
  )

  const invalid = cleanGitDiffTarget({
    repoPath: '/tmp/repo',
    scope: 'working',
    commitSha: '--upload-pack=evil',
  })
  assert.equal(invalid, null)
})

test('verifyGitDiffTargets matches sync behavior for subdirs, symlinks, files, missing paths, and deduplication', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-async-verify-')
  initRepo(repoDir)
  const subDir = join(repoDir, 'packages', 'sub')
  mkdirSync(subDir, { recursive: true })
  const regularFile = join(repoDir, 'README.md')
  const nonGit = makeTempDir(t, 'sa-git-async-nongit-')
  const linkHolder = makeTempDir(t, 'sa-git-async-link-')
  const symlinkToSub = join(linkHolder, 'linked-sub')
  symlinkSync(subDir, symlinkToSub)
  const realRoot = realpathSync(repoDir)

  assert.equal(await findGitRepoRoot(subDir), realRoot)
  assert.equal(await findGitRepoRoot(nonGit), null)

  const inputs = [
    { repoPath: subDir, scope: 'compare', sourceRef: 'feat', targetRef: 'main', label: 'Sub' },
    {
      repoPath: symlinkToSub,
      scope: 'compare',
      sourceRef: 'feat',
      targetRef: 'main',
      label: 'SymlinkDup',
    },
    { repoPath: repoDir, scope: 'compare', sourceRef: 'feat', targetRef: 'main', label: 'Dup' },
    { repoPath: regularFile, scope: 'working' },
    { repoPath: nonGit, scope: 'working' },
    { repoPath: join(nonGit, 'missing-dir'), scope: 'working' },
  ]

  const syncRes = verifyGitDiffTargetsSync(inputs)
  const asyncRes = await verifyGitDiffTargets(inputs)

  assert.deepEqual(asyncRes, syncRes)
  assert.equal(asyncRes.verified.length, 1)
  assert.equal(asyncRes.verified[0].repoPath, realRoot)
  assert.equal(asyncRes.verified[0].label, 'Sub')
  assert.equal(asyncRes.errors.length, 3)
  assert.match(asyncRes.errors[0], /repoPath is not a directory/)
  assert.match(asyncRes.errors[1], /repoPath is not a git repository/)
  assert.match(asyncRes.errors[2], /repoPath not found/)

  assert.deepEqual(await verifyGitDiffTargets([]), { verified: [], errors: [] })
  const allInvalid = await verifyGitDiffTargets([{ repoPath: '', scope: 'bogus' }])
  assert.deepEqual(allInvalid, verifyGitDiffTargetsSync([{ repoPath: '', scope: 'bogus' }]))
})

test('verifyGitDiffTargets yields to the event loop on deep directories without starving timers', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-eld-')
  initRepo(repoDir)
  let deepDir = repoDir
  for (let i = 0; i < 24; i++) {
    deepDir = join(deepDir, `d${i}`)
  }
  mkdirSync(deepDir, { recursive: true })

  const targets = Array.from({ length: 20 }, (_, i) => ({
    repoPath: deepDir,
    scope: 'compare' as const,
    sourceRef: `feat-${i}`,
    targetRef: 'main',
  }))

  const syncRes = verifyGitDiffTargetsSync(targets)

  let yieldCount = 0
  let running = true
  const scheduleProbe = () => {
    if (!running) return
    setImmediate(() => {
      if (!running) return
      yieldCount += 1
      scheduleProbe()
    })
  }
  const asyncH = monitorEventLoopDelay({ resolution: 1 })
  asyncH.enable()
  scheduleProbe()
  let asyncRes: Awaited<ReturnType<typeof verifyGitDiffTargets>>
  try {
    asyncRes = await verifyGitDiffTargets(targets)
    await new Promise((r) => setTimeout(r, 2))
  } finally {
    running = false
    asyncH.disable()
  }

  assert.deepEqual(asyncRes, syncRes)
  assert.equal(asyncRes.verified.length, 20)
  // Async path yields to the event loop between libuv fs calls rather than blocking synchronously.
  assert.ok(yieldCount >= 2, `expected multiple event-loop yields, got ${yieldCount}`)
  const asyncP95Ms = asyncH.percentile(95) / 1e6
  assert.ok(
    Number.isFinite(asyncP95Ms) && asyncP95Ms < 100,
    `expected async p95 event-loop lag < 100 ms, got ${asyncP95Ms.toFixed(2)} ms`,
  )
})

test('buildReadOnlyGitArgs disables diff.external and textconv for diff subcommands', async (t) => {
  assert.deepEqual(buildReadOnlyGitArgs(['diff', '--no-color', 'HEAD']), [
    '--no-optional-locks',
    '-c',
    'core.fsmonitor=false',
    '-c',
    'core.hooksPath=/dev/null',
    '-c',
    'protocol.ext.allow=never',
    'diff',
    '--no-ext-diff',
    '--no-textconv',
    '--no-color',
    'HEAD',
  ])

  const repoDir = makeTempDir(t, 'sa-git-diff-no-ext-')
  initRepo(repoDir)
  writeFileSync(join(repoDir, '.gitattributes'), '*.md diff=evil\n')
  git(repoDir, ['add', '.gitattributes'])
  git(repoDir, ['commit', '-m', 'add gitattributes'])

  const extMarker = join(repoDir, 'ext-diff-executed.txt')
  const textconvMarker = join(repoDir, 'textconv-executed.txt')
  git(repoDir, ['config', 'diff.external', `touch ${JSON.stringify(extMarker)} && true`])
  git(repoDir, ['config', 'diff.evil.textconv', `touch ${JSON.stringify(textconvMarker)} && cat`])
  writeFileSync(join(repoDir, 'README.md'), 'line 1\nline 2 modified\nline 3\n')

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status))
  const diff = await getGitFileDiff({
    path: repoDir,
    filePath: 'README.md',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in diff))
  assert.match(diff.diff, /\+line 2 modified/)
  assert.equal(existsSync(extMarker), false, 'diff.external must not execute')
  assert.equal(existsSync(textconvMarker), false, 'diff.*.textconv must not execute')
})
