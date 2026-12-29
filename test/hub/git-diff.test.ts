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
