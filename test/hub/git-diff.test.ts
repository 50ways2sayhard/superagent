import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, unlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import {
  buildReadOnlyGitArgs,
  getGitFileDiff,
  getGitStatus,
  MAX_DIFF_BYTES,
} from '../../src/hub/shared/git-diff.ts'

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

test('read-only git invocations pass --no-optional-locks and tolerate existing index.lock', async (t) => {
  assert.deepEqual(buildReadOnlyGitArgs(['status', '--porcelain=v1', '-uall', '-z']), [
    '--no-optional-locks',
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

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]
  const status = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in status), `unexpected error: ${'error' in status ? status.error : ''}`)
  assert.equal(status.files.length, 1)
  assert.equal(status.files[0].path, 'README.md')
  assert.equal(status.files[0].status, 'M')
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
