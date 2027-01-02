import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import { READONLY_DEBUG_ALLOWED_ROUTES } from '../../src/api/http.ts'
import { workspaceRoutes } from '../../src/api/routes/workspace.ts'
import {
  commitGitChanges,
  createPr,
  defaultExecCommand,
  getPrStatus,
  listGithubRepos,
  listPrReviewThreads,
  mergePr,
  pushGitBranch,
  replyToPrReviewThread,
  revertGitFile,
  setPrReviewThreadResolved,
  stageGitFiles,
  unstageGitFiles,
  type ExecCommandFn,
} from '../../src/hub/shared/git-actions.ts'
import { getGitStatus } from '../../src/hub/shared/git-diff.ts'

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

function withLocalGitExec(ghExec: ExecCommandFn): ExecCommandFn {
  return (binary, cwd, args, timeoutMs) => {
    if (binary === 'git') {
      return defaultExecCommand(binary, cwd, args, timeoutMs)
    }
    return ghExec(binary, cwd, args, timeoutMs)
  }
}

function makeTempDir(t: test.TestContext, prefix: string): string {
  const dir = mkdtempSync(join(tmpdir(), prefix))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  return dir
}

function initRepo(dir: string) {
  git(dir, ['init', '-b', 'main'])
  git(dir, ['config', 'user.name', 'Test User'])
  git(dir, ['config', 'user.email', 'test@example.com'])
  writeFileSync(join(dir, 'README.md'), 'line 1\nline 2\n')
  git(dir, ['add', '.'])
  git(dir, ['commit', '-m', 'initial commit'])
}

test('stage, unstage, revert, commit, and push update git status cleanly', async (t) => {
  const remoteDir = makeTempDir(t, 'sa-git-remote-')
  git(remoteDir, ['init', '--bare', '-b', 'main'])

  const repoDir = makeTempDir(t, 'sa-git-actions-')
  initRepo(repoDir)
  git(repoDir, ['remote', 'add', 'origin', remoteDir])
  git(repoDir, ['push', '-u', 'origin', 'main'])

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // Modify tracked file and create untracked file
  writeFileSync(join(repoDir, 'README.md'), 'line 1\nline 2 edited\n')
  writeFileSync(join(repoDir, 'temp.txt'), 'throwaway\n')

  // Stage README.md
  const stageRes = await stageGitFiles({
    path: repoDir,
    filePaths: ['README.md'],
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in stageRes))
  assert.equal(stageRes.ok, true)

  const statusStaged = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in statusStaged))
  const readmeStaged = statusStaged.files.find((f) => f.path === 'README.md')
  assert.equal(readmeStaged?.staged, true)

  // Unstage README.md
  const unstageRes = await unstageGitFiles({
    path: repoDir,
    filePaths: ['README.md'],
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in unstageRes))
  const statusUnstaged = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in statusUnstaged))
  const readmeUnstaged = statusUnstaged.files.find((f) => f.path === 'README.md')
  assert.equal(readmeUnstaged?.staged, false)
  assert.equal(readmeUnstaged?.unstaged, true)

  // Revert untracked file
  const revertUntracked = await revertGitFile({
    path: repoDir,
    filePath: 'temp.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in revertUntracked))
  assert.equal(existsSync(join(repoDir, 'temp.txt')), false)

  // Revert modified tracked file
  const revertTracked = await revertGitFile({
    path: repoDir,
    filePath: 'README.md',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in revertTracked))
  assert.equal(readFileSync(join(repoDir, 'README.md'), 'utf8'), 'line 1\nline 2\n')

  // Make a new change, commit with stageAll, and push to bare remote
  writeFileSync(join(repoDir, 'feature.ts'), 'export const ok = true\n')
  const commitRes = await commitGitChanges({
    path: repoDir,
    message: 'feat: add feature',
    stageAll: true,
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in commitRes))
  assert.ok(commitRes.commitSha && commitRes.commitSha.length >= 7)

  const pushRes = await pushGitBranch({
    path: repoDir,
    remote: 'origin',
    branch: 'main',
    projects,
    allowHostPaths: false,
  })
  assert.ok(!('error' in pushRes))
  assert.equal(pushRes.branch, 'main')

  const finalStatus = await getGitStatus({ path: repoDir, projects, allowHostPaths: false })
  assert.ok(!('error' in finalStatus))
  assert.equal(finalStatus.files.length, 0)
})

test('security guards reject path traversal, symlink escape, sensitive files, invalid refs, force-push, and non-admin custom paths', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-sec-proj-')
  const outsideDir = makeTempDir(t, 'sa-git-sec-out-')
  initRepo(repoDir)
  writeFileSync(join(outsideDir, 'outside.txt'), 'secret\n')
  writeFileSync(join(repoDir, '.env'), 'SECRET=123\n')
  symlinkSync(join(outsideDir, 'outside.txt'), join(repoDir, 'escape.txt'))

  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // 1. Non-admin custom path -> 403
  const outsideStage = await stageGitFiles({
    path: outsideDir,
    all: true,
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in outsideStage)
  assert.equal(outsideStage.status, 403)

  // 2. Path traversal -> 403
  const traversalStage = await stageGitFiles({
    path: repoDir,
    filePaths: ['../outside.txt'],
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in traversalStage)
  assert.equal(traversalStage.status, 403)

  // 3. Symlink escape -> 403
  const symlinkRevert = await revertGitFile({
    path: repoDir,
    filePath: 'escape.txt',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in symlinkRevert)
  assert.equal(symlinkRevert.status, 403)

  // 4. Sensitive file (.env) -> 403
  const envStage = await stageGitFiles({
    path: repoDir,
    filePaths: ['.env'],
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in envStage)
  assert.equal(envStage.status, 403)
  assert.equal(envStage.code, 'SENSITIVE_FILE_BLOCKED')

  // 5. Force push explicitly blocked -> 400
  const forcePush = await pushGitBranch({
    path: repoDir,
    force: true,
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in forcePush)
  assert.equal(forcePush.status, 400)
  assert.match(forcePush.error, /force push is blocked/i)

  // 6. Invalid git ref (flag injection or refspec +) -> 400
  const badRemote = await pushGitBranch({
    path: repoDir,
    remote: '--upload-pack=evil',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in badRemote)
  assert.equal(badRemote.status, 400)

  const plusBranch = await pushGitBranch({
    path: repoDir,
    branch: '+main',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in plusBranch)
  assert.equal(plusBranch.status, 400)

  const badPrBase = await createPr({
    path: repoDir,
    title: 'Test PR',
    baseRef: '--exec=evil',
    projects,
    allowHostPaths: false,
  })
  assert.ok('error' in badPrBase)
  assert.equal(badPrBase.status, 400)

  // 7. Route handler wrapper returns 403 for non-admin custom path
  const routeResult = await workspaceRoutes['fs/pr-status'].run(
    { projects } as never,
    { name: 'bob', admin: false } as never,
    { path: outsideDir },
  )
  assert.equal((routeResult as { status?: number }).status, 403)
})

test('getPrStatus, createPr, and mergePr handle gh states including missing/unauthenticated gh', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-pr-')
  initRepo(repoDir)
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repoDir }]

  // Case 1: gh missing (ENOENT) -> non-blocking notice
  const missingGh: ExecCommandFn = async (binary) => {
    assert.equal(binary, 'gh')
    return { stdout: '', stderr: 'spawn gh ENOENT', exitCode: 1, timedOut: false, enoent: true }
  }
  const missingRes = await getPrStatus({
    path: repoDir,
    projects,
    allowHostPaths: false,
    exec: missingGh,
  })
  assert.ok(!('error' in missingRes))
  assert.equal(missingRes.ghAvailable, false)
  assert.equal(missingRes.ghAuthenticated, false)
  assert.match(missingRes.ghNotice ?? '', /not installed/i)
  assert.equal(missingRes.pr, null)

  // Case 2: gh unauthenticated -> non-blocking notice
  const unauthGh: ExecCommandFn = async (_bin, _cwd, args) => {
    if (args[0] === '--version') {
      return {
        stdout: 'gh version 2.60.0',
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    return {
      stdout: '',
      stderr: 'You are not logged into any GitHub hosts. Run gh auth login',
      exitCode: 1,
      timedOut: false,
      enoent: false,
    }
  }
  const unauthRes = await getPrStatus({
    path: repoDir,
    projects,
    allowHostPaths: false,
    exec: unauthGh,
  })
  assert.ok(!('error' in unauthRes))
  assert.equal(unauthRes.ghAvailable, true)
  assert.equal(unauthRes.ghAuthenticated, false)
  assert.match(unauthRes.ghNotice ?? '', /gh auth login/i)

  // Case 3: PR with passing & failing checks
  const prJson = JSON.stringify({
    number: 418,
    title: 'feat: PR workflow',
    url: 'https://github.com/50ways2sayhard/superagent/pull/418',
    state: 'OPEN',
    isDraft: false,
    headRefName: 'feat/pr-workflow',
    baseRefName: 'master',
    mergeable: 'MERGEABLE',
    reviewDecision: 'APPROVED',
    statusCheckRollup: [
      { name: 'backend-verify', status: 'COMPLETED', conclusion: 'SUCCESS' },
      { name: 'gui-verify', status: 'COMPLETED', conclusion: 'FAILURE' },
      { name: 'lint', status: 'IN_PROGRESS', conclusion: '' },
    ],
  })
  const fullGh: ExecCommandFn = async (_bin, _cwd, args) => {
    if (args[0] === '--version') {
      return {
        stdout: 'gh version 2.60.0',
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    if (args[0] === 'auth') {
      return { stdout: 'Logged in', stderr: '', exitCode: 0, timedOut: false, enoent: false }
    }
    if (args[0] === 'pr' && args[1] === 'view') {
      return { stdout: prJson, stderr: '', exitCode: 0, timedOut: false, enoent: false }
    }
    if (args[0] === 'pr' && args[1] === 'create') {
      return {
        stdout: 'https://github.com/50ways2sayhard/superagent/pull/418\n',
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    if (args[0] === 'pr' && args[1] === 'merge') {
      return {
        stdout: 'Merged pull request #418',
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    return { stdout: '', stderr: 'unexpected', exitCode: 1, timedOut: false, enoent: false }
  }

  const statusRes = await getPrStatus({
    path: repoDir,
    projects,
    allowHostPaths: false,
    exec: fullGh,
  })
  assert.ok(!('error' in statusRes))
  assert.equal(statusRes.ghAvailable, true)
  assert.equal(statusRes.ghAuthenticated, true)
  assert.equal(statusRes.pr?.number, 418)
  assert.equal(statusRes.pr?.checksPassed, 1)
  assert.equal(statusRes.pr?.checksFailed, 1)
  assert.equal(statusRes.pr?.checksPending, 1)
  assert.equal(statusRes.pr?.checksTotal, 3)

  const createRes = await createPr({
    path: repoDir,
    title: 'feat: PR workflow',
    body: 'Adds inline review comments',
    projects,
    allowHostPaths: false,
    exec: fullGh,
  })
  assert.ok(!('error' in createRes))
  assert.equal(createRes.number, 418)
  assert.match(createRes.url, /\/pull\/418$/)

  const mergeRes = await mergePr({
    path: repoDir,
    prNumber: 418,
    method: 'squash',
    projects,
    allowHostPaths: false,
    exec: fullGh,
  })
  assert.ok(!('error' in mergeRes))
  assert.equal(mergeRes.merged, true)

  const badMethod = await mergePr({
    path: repoDir,
    prNumber: 418,
    method: 'force',
    projects,
    allowHostPaths: false,
    exec: fullGh,
  })
  assert.ok('error' in badMethod)
  assert.equal(badMethod.status, 400)
})

test('monorepo containment and bulk staging sensitive-file guards block escapes and secrets', async (t) => {
  // 1. Monorepo subdirectory project cannot mutate parent repo when allowHostPaths is false.
  const monorepoDir = makeTempDir(t, 'sa-git-monorepo-')
  initRepo(monorepoDir)
  const subDir = join(monorepoDir, 'packages', 'app')
  mkdirSync(subDir, { recursive: true })
  writeFileSync(join(subDir, 'index.ts'), 'export const a = 1\n')
  const monoProjects: ProjectConfig[] = [{ name: 'app', kind: 'local', path: subDir }]

  const monoStage = await stageGitFiles({
    path: subDir,
    all: true,
    projects: monoProjects,
    allowHostPaths: false,
  })
  assert.ok('error' in monoStage)
  assert.equal(monoStage.status, 403)
  assert.equal(monoStage.code, 'CUSTOM_PATH_FORBIDDEN')

  // 2. Bulk staging (`all: true` and `stageAll: true`) rejects sensitive files (.env, *.pem) even for admin.
  const repoDir = makeTempDir(t, 'sa-git-bulk-sensitive-')
  initRepo(repoDir)
  writeFileSync(join(repoDir, 'ok.ts'), 'export const ok = true\n')
  writeFileSync(join(repoDir, '.env'), 'API_KEY=secret\n')

  const stageAllSensitive = await stageGitFiles({
    path: repoDir,
    all: true,
    allowHostPaths: true,
  })
  assert.ok('error' in stageAllSensitive)
  assert.equal(stageAllSensitive.status, 403)
  assert.equal(stageAllSensitive.code, 'SENSITIVE_FILE_BLOCKED')

  const commitAllSensitive = await commitGitChanges({
    path: repoDir,
    message: 'should block .env',
    stageAll: true,
    allowHostPaths: true,
  })
  assert.ok('error' in commitAllSensitive)
  assert.equal(commitAllSensitive.status, 403)
  assert.equal(commitAllSensitive.code, 'SENSITIVE_FILE_BLOCKED')
})

test('revertGitFile safely handles renames and rejects ignored, clean, directory, and admin symlinked-parent paths', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-revert-edge-')
  const outsideDir = makeTempDir(t, 'sa-git-revert-out-')
  initRepo(repoDir)
  mkdirSync(join(repoDir, 'src'), { recursive: true })
  writeFileSync(join(repoDir, 'src', 'app.ts'), 'export const v = 1\n')
  writeFileSync(join(repoDir, '.gitignore'), 'ignored.log\n')
  git(repoDir, ['add', '.'])
  git(repoDir, ['commit', '-m', 'add src and gitignore'])

  // 1. Staged rename (`R`): restores oldPath from HEAD and removes newPath.
  git(repoDir, ['mv', 'src/app.ts', 'src/renamed.ts'])
  const revertRename = await revertGitFile({
    path: repoDir,
    filePath: 'src/renamed.ts',
    allowHostPaths: true,
  })
  assert.ok(!('error' in revertRename))
  assert.equal(existsSync(join(repoDir, 'src', 'app.ts')), true)
  assert.equal(readFileSync(join(repoDir, 'src', 'app.ts'), 'utf8'), 'export const v = 1\n')
  assert.equal(existsSync(join(repoDir, 'src', 'renamed.ts')), false)

  // 2. .gitignore'd file is rejected with 400 and NOT deleted.
  writeFileSync(join(repoDir, 'ignored.log'), 'keep me\n')
  const revertIgnored = await revertGitFile({
    path: repoDir,
    filePath: 'ignored.log',
    allowHostPaths: true,
  })
  assert.ok('error' in revertIgnored)
  assert.equal(revertIgnored.status, 400)
  assert.equal(existsSync(join(repoDir, 'ignored.log')), true)

  // 3. Clean tracked file is rejected with 400.
  const revertClean = await revertGitFile({
    path: repoDir,
    filePath: 'README.md',
    allowHostPaths: true,
  })
  assert.ok('error' in revertClean)
  assert.equal(revertClean.status, 400)

  // 4. Tracked directory is rejected with 400 and NOT wiped.
  writeFileSync(join(repoDir, 'src', 'app.ts'), 'export const v = 2\n')
  const revertDir = await revertGitFile({
    path: repoDir,
    filePath: 'src',
    allowHostPaths: true,
  })
  assert.ok('error' in revertDir)
  assert.equal(revertDir.status, 400)
  assert.equal(existsSync(join(repoDir, 'src', 'app.ts')), true)

  // 5. Admin symlinked parent dir escape is rejected with 403 and target outside repo is untouched.
  writeFileSync(join(outsideDir, 'victim.txt'), 'do not delete\n')
  symlinkSync(outsideDir, join(repoDir, 'linked-dir'))
  const revertSymlinkParent = await revertGitFile({
    path: repoDir,
    filePath: 'linked-dir/victim.txt',
    allowHostPaths: true,
  })
  assert.ok('error' in revertSymlinkParent)
  assert.equal(revertSymlinkParent.status, 403)
  assert.equal(existsSync(join(outsideDir, 'victim.txt')), true)
})

test('pushGitBranch blocks local filesystem paths as remote and passes refs/heads/<branch>', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-push-remote-')
  const otherDir = makeTempDir(t, 'sa-git-push-other-')
  initRepo(repoDir)
  git(otherDir, ['init', '--bare', '-b', 'main'])

  // Local path as remote must be rejected with 400.
  const localPathRemote = await pushGitBranch({
    path: repoDir,
    remote: otherDir,
    branch: 'main',
    allowHostPaths: true,
  })
  assert.ok('error' in localPathRemote)
  assert.equal(localPathRemote.status, 400)

  // Unknown remote name must be rejected with 400.
  const unknownRemote = await pushGitBranch({
    path: repoDir,
    remote: 'nonexistent',
    branch: 'main',
    allowHostPaths: true,
  })
  assert.ok('error' in unknownRemote)
  assert.equal(unknownRemote.status, 400)

  // Valid remote passes `-- <remote> refs/heads/<branch>`.
  git(repoDir, ['remote', 'add', 'origin', otherDir])
  const recorded: string[][] = []
  const spyExec: ExecCommandFn = async (_bin, _cwd, args) => {
    recorded.push(args)
    return {
      stdout: 'https://example.com/repo.git\n',
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    }
  }
  const okPush = await pushGitBranch({
    path: repoDir,
    remote: 'origin',
    branch: 'main',
    allowHostPaths: true,
    exec: spyExec,
  })
  assert.ok(!('error' in okPush))
  assert.deepEqual(recorded[0], ['remote', 'get-url', '--', 'origin'])
  assert.deepEqual(recorded[1], ['push', '-u', '--', 'origin', 'refs/heads/main'])
})

test('getPrStatus invokes gh pr view in a single spawn and maps EXPECTED status to pending', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-pr-single-')
  initRepo(repoDir)

  let callCount = 0
  const singleGh: ExecCommandFn = async (binary, _cwd, args) => {
    callCount++
    assert.equal(binary, 'gh')
    assert.equal(args[0], 'pr')
    assert.equal(args[1], 'view')
    return {
      stdout: JSON.stringify({
        number: 99,
        title: 'test',
        url: 'https://github.com/org/repo/pull/99',
        state: 'OPEN',
        isDraft: false,
        headRefName: 'feat/x',
        baseRefName: 'main',
        mergeable: 'MERGEABLE',
        reviewDecision: '',
        statusCheckRollup: [
          { context: 'ci/expected', state: 'EXPECTED' },
          { name: 'ci/skip', status: 'COMPLETED', conclusion: 'SKIPPED' },
        ],
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    }
  }

  const res = await getPrStatus({ path: repoDir, allowHostPaths: true, exec: singleGh })
  assert.ok(!('error' in res))
  assert.equal(callCount, 1)
  assert.equal(res.pr?.checksPending, 1)
  assert.equal(res.pr?.checksPassed, 0)
  assert.equal(res.pr?.checksTotal, 2)
})

test('stageGitFiles({ all: true }) and commitGitChanges({ stageAll: true }) handle staged deletions (D ) and staged renames (R , RM)', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-stage-all-renames-')
  initRepo(repoDir)
  writeFileSync(join(repoDir, 'gone.txt'), 'to be deleted\n')
  writeFileSync(join(repoDir, 'old-clean.txt'), 'clean rename content\n')
  writeFileSync(join(repoDir, 'old-mod.txt'), 'modified rename content\n')
  git(repoDir, ['add', '.'])
  git(repoDir, ['commit', '-m', 'add fixtures'])

  // 1. Staged deletion (`D `) + staged pure rename (`R `) -> stageAll succeeds without exit 128
  git(repoDir, ['rm', 'gone.txt'])
  git(repoDir, ['mv', 'old-clean.txt', 'new-clean.txt'])

  const stageCleanRes = await stageGitFiles({
    path: repoDir,
    all: true,
    allowHostPaths: true,
  })
  assert.ok(!('error' in stageCleanRes), `stageGitFiles failed: ${JSON.stringify(stageCleanRes)}`)

  const commitCleanRes = await commitGitChanges({
    path: repoDir,
    message: 'commit staged deletion and rename',
    stageAll: true,
    allowHostPaths: true,
  })
  assert.ok(
    !('error' in commitCleanRes),
    `commitGitChanges failed: ${JSON.stringify(commitCleanRes)}`,
  )
  assert.equal(existsSync(join(repoDir, 'gone.txt')), false)
  assert.equal(existsSync(join(repoDir, 'old-clean.txt')), false)
  assert.equal(readFileSync(join(repoDir, 'new-clean.txt'), 'utf8'), 'clean rename content\n')

  // 2. Staged rename with further unstaged modification (`RM`) -> stages new path and commits
  git(repoDir, ['mv', 'old-mod.txt', 'new-mod.txt'])
  writeFileSync(join(repoDir, 'new-mod.txt'), 'modified rename content\nplus extra line\n')

  const stageRmRes = await stageGitFiles({
    path: repoDir,
    all: true,
    allowHostPaths: true,
  })
  assert.ok(!('error' in stageRmRes), `stageGitFiles(RM) failed: ${JSON.stringify(stageRmRes)}`)

  const commitRmRes = await commitGitChanges({
    path: repoDir,
    message: 'commit RM rename',
    stageAll: true,
    allowHostPaths: true,
  })
  assert.ok(
    !('error' in commitRmRes),
    `commitGitChanges(RM) failed: ${JSON.stringify(commitRmRes)}`,
  )
  assert.equal(existsSync(join(repoDir, 'old-mod.txt')), false)
  assert.equal(
    readFileSync(join(repoDir, 'new-mod.txt'), 'utf8'),
    'modified rename content\nplus extra line\n',
  )

  const finalStatus = await getGitStatus({ path: repoDir, allowHostPaths: true })
  assert.ok(!('error' in finalStatus))
  assert.equal(finalStatus.files.length, 0)
})

test('revertGitFile restores overwritten HEAD blob when reverting a staged rename onto an existing HEAD path', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-revert-overwrite-')
  initRepo(repoDir)
  writeFileSync(join(repoDir, 'old.ts'), 'export const source = "old"\n')
  writeFileSync(join(repoDir, 'existing.ts'), 'export const target = "existing"\n')
  git(repoDir, ['add', '.'])
  git(repoDir, ['commit', '-m', 'add old and existing'])

  const recorded: string[][] = []
  const spyExec: ExecCommandFn = async (_bin, _cwd, args) => {
    recorded.push(args)
    if (args[0] === 'status') {
      return {
        stdout: 'R  existing.ts\0old.ts\0',
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    if (args[0] === 'cat-file' && args[1] === '-t' && args[2] === 'HEAD:existing.ts') {
      return {
        stdout: 'blob\n',
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    return { stdout: '', stderr: '', exitCode: 0, timedOut: false, enoent: false }
  }

  const revertRes = await revertGitFile({
    path: repoDir,
    filePath: 'existing.ts',
    allowHostPaths: true,
    exec: spyExec,
  })
  assert.ok(!('error' in revertRes), `revertGitFile failed: ${JSON.stringify(revertRes)}`)
  assert.deepEqual(recorded[1], ['reset', 'HEAD', '--', 'existing.ts', 'old.ts'])
  assert.deepEqual(recorded[2], ['checkout', 'HEAD', '--', 'old.ts'])
  assert.deepEqual(recorded[3], ['cat-file', '-t', 'HEAD:existing.ts'])
  assert.deepEqual(recorded[4], ['checkout', 'HEAD', '--', 'existing.ts'])
  // existing.ts must NOT be unlinked when HEAD:existing.ts is a blob.
  assert.equal(existsSync(join(repoDir, 'existing.ts')), true)
})

test('listGithubRepos handles org/collaborator repos via gh api, query/limit/truncation, auth errors, malformed JSON, and sanitization', async () => {
  const sampleRestJson = JSON.stringify([
    {
      full_name: 'acme-org/superagent',
      name: 'superagent',
      url: 'https://api.github.com/repos/acme-org/superagent',
      html_url: 'https://github.com/acme-org/superagent',
      clone_url: 'https://github.com/acme-org/superagent.git',
      ssh_url: 'git@github.com:acme-org/superagent.git',
      default_branch: 'master',
      visibility: 'private',
      private: true,
      updated_at: '2026-12-28T10:00:00Z',
      description: 'Multi-agent workspace control plane',
    },
    {
      full_name: '50ways2sayhard/agent-skills',
      name: 'agent-skills',
      url: 'https://api.github.com/repos/50ways2sayhard/agent-skills',
      html_url: 'https://github.com/50ways2sayhard/agent-skills',
      clone_url: 'https://github.com/50ways2sayhard/agent-skills.git',
      ssh_url: '-bad-ssh-url',
      default_branch: 'main',
      visibility: 'public',
      private: false,
      updated_at: '2026-12-25T08:30:00Z',
      description: 'Reusable agent skills',
    },
    {
      nameWithOwner: '50ways2sayhard/docs-site',
      name: 'docs-site',
      url: 'https://github.com/50ways2sayhard/docs-site',
      defaultBranchRef: { name: '-bad-branch' },
      visibility: 'INTERNAL',
      isPrivate: false,
      updatedAt: '2026-12-20T00:00:00Z',
    },
    {
      nameWithOwner: '50ways2sayhard/empty-repo',
      name: 'empty-repo',
      url: 'https://github.com/50ways2sayhard/empty-repo',
      defaultBranchRef: null,
      visibility: 'PUBLIC',
      isPrivate: false,
      updatedAt: '2026-12-19T00:00:00Z',
    },
  ])

  const capturedArgs: string[][] = []
  const okExec: ExecCommandFn = async (binary, _cwd, args) => {
    assert.equal(binary, 'gh')
    capturedArgs.push(args)
    return { stdout: sampleRestJson, stderr: '', exitCode: 0, timedOut: false, enoent: false }
  }

  // 1. Default listing uses gh api user/repos (including org/collaborator repos)
  const listRes = await listGithubRepos({ exec: okExec })
  assert.ok(!('error' in listRes))
  assert.equal(listRes.ghAvailable, true)
  assert.equal(listRes.ghAuthenticated, true)
  assert.equal(listRes.ghNotice, undefined)
  assert.equal(listRes.truncated, false)
  assert.equal(listRes.repos.length, 4)
  assert.equal(listRes.repos[0]?.nameWithOwner, 'acme-org/superagent')
  assert.equal(listRes.repos[0]?.url, 'https://github.com/acme-org/superagent')
  assert.equal(listRes.repos[0]?.cloneUrl, 'https://github.com/acme-org/superagent.git')
  assert.equal(listRes.repos[0]?.sshUrl, 'git@github.com:acme-org/superagent.git')
  assert.equal(listRes.repos[0]?.defaultBranch, 'master')
  assert.equal(listRes.repos[0]?.visibility, 'private')
  assert.equal(listRes.repos[0]?.updatedAt, '2026-12-28T10:00:00Z')
  assert.equal(listRes.repos[1]?.visibility, 'public')
  assert.equal(listRes.repos[1]?.sshUrl, undefined)
  // Leading '-' branch is sanitized to null; empty repo defaultBranchRef: null -> null.
  assert.equal(listRes.repos[2]?.defaultBranch, null)
  assert.equal(listRes.repos[2]?.visibility, 'internal')
  assert.equal(listRes.repos[3]?.defaultBranch, null)
  assert.deepEqual(capturedArgs[0], [
    'api',
    'user/repos?affiliation=owner,collaborator,organization_member&sort=updated&per_page=100',
  ])

  // 2. Query filtering, leading '-' query never enters gh args, and control chars/length sanitized
  const flagQueryRes = await listGithubRepos({ query: '--hostname=evil', exec: okExec })
  assert.ok(!('error' in flagQueryRes))
  assert.deepEqual(capturedArgs[1], capturedArgs[0])
  assert.equal(
    capturedArgs[1]?.some((arg) => arg.includes('--hostname=evil')),
    false,
  )
  const shortFlagQueryRes = await listGithubRepos({ query: '-h', exec: okExec })
  assert.ok(!('error' in shortFlagQueryRes))
  assert.equal(capturedArgs[2]?.includes('-h'), false)

  const controlCharQueryRes = await listGithubRepos({
    query: `\x00skills\x1f${' '.repeat(5)}`,
    limit: 1,
    exec: okExec,
  })
  assert.ok(!('error' in controlCharQueryRes))
  assert.equal(controlCharQueryRes.repos.length, 1)
  assert.equal(controlCharQueryRes.repos[0]?.nameWithOwner, '50ways2sayhard/agent-skills')

  // Over-length query (> 200 chars) is capped safely without throwing.
  const longQueryRes = await listGithubRepos({ query: 'a'.repeat(500), exec: okExec })
  assert.ok(!('error' in longQueryRes))
  assert.equal(longQueryRes.repos.length, 0)

  // 3. Truncation flag when filtered > limit or API returns 100 items
  const slicedRes = await listGithubRepos({ limit: 2, exec: okExec })
  assert.ok(!('error' in slicedRes))
  assert.equal(slicedRes.repos.length, 2)
  assert.equal(slicedRes.truncated, true)

  const hundredRepos = JSON.stringify(
    Array.from({ length: 100 }, (_, i) => ({
      full_name: `org/repo-${i}`,
      name: `repo-${i}`,
      html_url: `https://github.com/org/repo-${i}`,
      default_branch: 'main',
      visibility: 'public',
    })),
  )
  const cappedRes = await listGithubRepos({
    limit: 999999,
    exec: async () => ({
      stdout: hundredRepos,
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    }),
  })
  assert.ok(!('error' in cappedRes))
  assert.equal(cappedRes.repos.length, 100)
  assert.equal(cappedRes.truncated, true)

  // 4. Invalid limit matrix rejected with 400
  for (const bad of [-1, 0, 1.5, Number.NaN]) {
    const res = await listGithubRepos({ limit: bad, exec: okExec })
    assert.ok('error' in res, `expected 400 for limit=${String(bad)}`)
    assert.equal(res.status, 400)
  }

  // 5. Missing gh (ENOENT) -> non-500 structured response
  const missingRes = await listGithubRepos({
    exec: async () => ({
      stdout: '',
      stderr: 'spawn gh ENOENT',
      exitCode: 1,
      timedOut: false,
      enoent: true,
    }),
  })
  assert.ok(!('error' in missingRes))
  assert.equal(missingRes.ghAvailable, false)
  assert.equal(missingRes.ghAuthenticated, false)
  assert.equal(missingRes.truncated, false)
  assert.match(missingRes.ghNotice ?? '', /not installed/i)
  assert.deepEqual(missingRes.repos, [])

  // 6. Unauthenticated & expired/revoked token gh errors -> ghAuthenticated: false
  for (const stderr of [
    'You are not logged into any GitHub hosts. Run gh auth login',
    'gh: Bad credentials (HTTP 401)',
    'The token has expired. Run gh auth refresh to re-authenticate.',
    'error authenticating with github.com: missing required scopes',
  ]) {
    const unauthRes = await listGithubRepos({
      exec: async () => ({
        stdout: '',
        stderr,
        exitCode: 1,
        timedOut: false,
        enoent: false,
      }),
    })
    assert.ok(!('error' in unauthRes))
    assert.equal(unauthRes.ghAvailable, true)
    assert.equal(unauthRes.ghAuthenticated, false)
    assert.match(unauthRes.ghNotice ?? '', /gh auth login/i)
    assert.deepEqual(unauthRes.repos, [])
  }

  // 7. Non-auth stderr is redacted and truncated in ghNotice
  const leakyStderr =
    'proxy error via http://alice:supersecret@proxy.internal:8080 ' +
    'with ghp_1234567890abcdef and github_pat_9999999999 and Bearer tok_abc123 ' +
    'x'.repeat(300)
  const sanitizedRes = await listGithubRepos({
    exec: async () => ({
      stdout: '',
      stderr: leakyStderr,
      exitCode: 1,
      timedOut: false,
      enoent: false,
    }),
  })
  assert.ok(!('error' in sanitizedRes))
  assert.equal(sanitizedRes.ghAvailable, true)
  assert.equal(sanitizedRes.ghAuthenticated, true)
  assert.ok((sanitizedRes.ghNotice ?? '').length <= 240)
  assert.equal((sanitizedRes.ghNotice ?? '').includes('supersecret'), false)
  assert.equal((sanitizedRes.ghNotice ?? '').includes('ghp_1234567890abcdef'), false)
  assert.equal((sanitizedRes.ghNotice ?? '').includes('github_pat_9999999999'), false)
  assert.equal((sanitizedRes.ghNotice ?? '').includes('tok_abc123'), false)
  assert.match(sanitizedRes.ghNotice ?? '', /\[REDACTED\]/)

  // 8. Malformed and non-array JSON -> structured notice, no crash
  for (const badStdout of ['{not-json', '{"message":"API rate limit exceeded"}']) {
    const parseErrRes = await listGithubRepos({
      exec: async () => ({
        stdout: badStdout,
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }),
    })
    assert.ok(!('error' in parseErrRes))
    assert.equal(parseErrRes.ghAvailable, true)
    assert.equal(parseErrRes.ghAuthenticated, true)
    assert.match(parseErrRes.ghNotice ?? '', /Failed to parse/i)
    assert.deepEqual(parseErrRes.repos, [])
  }

  // 9. Timeout -> 504
  const timeoutRes = await listGithubRepos({
    exec: async () => ({
      stdout: '',
      stderr: 'timed out',
      exitCode: 1,
      timedOut: true,
      enoent: false,
    }),
  })
  assert.ok('error' in timeoutRes)
  assert.equal(timeoutRes.status, 504)
})

test('workspace/github-repos route requires admin and validates limit matrix', async () => {
  const route = workspaceRoutes['workspace/github-repos']
  assert.ok(route, 'workspace/github-repos route must be registered')
  assert.equal(route.admin, true, 'workspace/github-repos must require admin authentication')
  assert.equal(
    READONLY_DEBUG_ALLOWED_ROUTES.has('workspace/github-repos'),
    false,
    'readonly_debug tokens must not access workspace/github-repos',
  )

  for (const bad of ['not-a-number', '0', '-1', '1.5', -1, 1.5, Number.NaN]) {
    const res = await route.run({} as never, { login: 'admin', admin: true } as never, {
      limit: bad,
    })
    assert.equal((res as { status?: number }).status, 400, `expected 400 for limit=${String(bad)}`)
  }
})

test('listPrReviewThreads paginates GraphQL review threads, detects bots, counts states, and handles errors', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-pr-threads-')
  initRepo(repoDir)

  const recorded: string[][] = []
  const paginatedExec: ExecCommandFn = async (binary, _cwd, args) => {
    assert.equal(binary, 'gh')
    recorded.push(args)
    if (args[0] === 'pr' && args[1] === 'view') {
      return {
        stdout: JSON.stringify({
          number: 142,
          url: 'https://github.com/50ways2sayhard/superagent/pull/142',
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    if (args[0] === 'api' && args[1] === 'graphql') {
      const hasCursor = args.includes('after=CURSOR_1')
      if (!hasCursor) {
        return {
          stdout: JSON.stringify({
            data: {
              repository: {
                pullRequest: {
                  number: 142,
                  url: 'https://github.com/50ways2sayhard/superagent/pull/142',
                  reviewThreads: {
                    pageInfo: { hasNextPage: true, endCursor: 'CURSOR_1' },
                    nodes: [
                      {
                        id: 'PRRT_kwDO_1',
                        path: 'src/hub/shared/git-actions.ts',
                        line: 854,
                        originalLine: 854,
                        diffSide: 'RIGHT',
                        isResolved: false,
                        isOutdated: false,
                        comments: {
                          nodes: [
                            {
                              id: 'PRRC_1',
                              databaseId: 101,
                              body: 'Handle empty reviewThreads nodes safely.',
                              url: 'https://github.com/50ways2sayhard/superagent/pull/142#discussion_r101',
                              createdAt: '2026-12-30T10:00:00Z',
                              authorAssociation: 'COLLABORATOR',
                              author: { __typename: 'User', login: 'alex-chen' },
                            },
                          ],
                        },
                      },
                      {
                        id: 'PRRT_kwDO_2',
                        path: 'src/api/routes/workspace.ts',
                        line: null,
                        originalLine: 142,
                        diffSide: 'LEFT',
                        isResolved: false,
                        isOutdated: true,
                        comments: {
                          nodes: [
                            {
                              id: 'PRRC_2',
                              body: 'Automated lint check note.',
                              createdAt: '2026-12-30T10:05:00Z',
                              author: { __typename: 'Bot', login: 'github-actions' },
                            },
                          ],
                        },
                      },
                    ],
                  },
                },
              },
            },
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 142,
                url: 'https://github.com/50ways2sayhard/superagent/pull/142',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [
                    {
                      id: 'PRRT_kwDO_3',
                      path: 'src/hub/shared/git-actions.ts',
                      line: 871,
                      originalLine: 871,
                      diffSide: 'RIGHT',
                      isResolved: true,
                      isOutdated: false,
                      resolvedBy: { login: 'maya-lin' },
                      comments: {
                        nodes: [
                          {
                            id: 'PRRC_3',
                            body: 'Preserve cursor pagination token.',
                            createdAt: '2026-12-30T09:00:00Z',
                            authorAssociation: 'MEMBER',
                            author: { __typename: 'User', login: 'maya-lin' },
                          },
                        ],
                      },
                    },
                  ],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }
    throw new Error(`Unexpected gh args: ${args.join(' ')}`)
  }

  const res = await listPrReviewThreads({
    path: repoDir,
    allowHostPaths: true,
    exec: paginatedExec,
  })
  assert.ok(!('error' in res))
  assert.equal(res.prNumber, 142)
  assert.equal(res.threads.length, 3)
  assert.equal(res.unresolvedCount, 1)
  assert.equal(res.outdatedCount, 1)
  assert.equal(res.resolvedCount, 1)
  assert.equal(res.threads[0]?.comments[0]?.author, 'alex-chen')
  assert.equal(res.threads[0]?.comments[0]?.isBot, false)
  assert.equal(res.threads[1]?.diffSide, 'LEFT')
  assert.equal(res.threads[1]?.comments[0]?.isBot, true)
  assert.equal(res.threads[2]?.resolvedBy, 'maya-lin')
  assert.equal(recorded.length, 3)
  assert.ok(recorded[2]?.includes('after=CURSOR_1'))

  // Invalid prNumber rejected with 400.
  const badPr = await listPrReviewThreads({ path: repoDir, prNumber: 0, allowHostPaths: true })
  assert.ok('error' in badPr)
  assert.equal(badPr.status, 400)

  // Missing gh (ENOENT) returns structured non-500 response.
  const missingGh = await listPrReviewThreads({
    path: repoDir,
    allowHostPaths: true,
    exec: async () => ({
      stdout: '',
      stderr: 'spawn gh ENOENT',
      exitCode: 1,
      timedOut: false,
      enoent: true,
    }),
  })
  assert.ok(!('error' in missingGh))
  assert.equal(missingGh.ghAvailable, false)
  assert.deepEqual(missingGh.threads, [])

  // GraphQL error array is surfaced and redacted.
  const gqlErr = await listPrReviewThreads({
    path: repoDir,
    allowHostPaths: true,
    exec: async (_bin, _cwd, args) => {
      if (args[0] === 'pr') {
        return {
          stdout: JSON.stringify({
            number: 142,
            url: 'https://github.com/50ways2sayhard/superagent/pull/142',
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      return {
        stdout: JSON.stringify({
          errors: [{ message: 'Resource not accessible with ghp_secret123456' }],
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    },
  })
  assert.ok(!('error' in gqlErr))
  assert.match(gqlErr.ghNotice ?? '', /\[REDACTED\]/)
  assert.equal((gqlErr.ghNotice ?? '').includes('ghp_secret123456'), false)
})

test('replyToPrReviewThread and setPrReviewThreadResolved invoke GraphQL mutations, validate inputs, and classify scope errors', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-pr-mutations-')
  initRepo(repoDir)

  // Validation checks
  const badId = await replyToPrReviewThread({
    path: repoDir,
    threadId: '--bad-flag',
    body: 'hello',
    allowHostPaths: true,
  })
  assert.ok('error' in badId)
  assert.equal(badId.status, 400)

  const emptyBody = await replyToPrReviewThread({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    body: '   ',
    allowHostPaths: true,
  })
  assert.ok('error' in emptyBody)
  assert.equal(emptyBody.status, 400)

  const badResolved = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    resolved: undefined,
    allowHostPaths: true,
  })
  assert.ok('error' in badResolved)
  assert.equal(badResolved.status, 400)

  // Reply mutation success
  const capturedReplyArgs: string[][] = []
  const replyRes = await replyToPrReviewThread({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    body: 'Fixed in latest commit!',
    allowHostPaths: true,
    exec: withLocalGitExec(async (binary, _cwd, args) => {
      assert.equal(binary, 'gh')
      capturedReplyArgs.push(args)
      return {
        stdout: JSON.stringify({
          data: {
            addPullRequestReviewThreadReply: {
              comment: {
                id: 'PRRC_new',
                databaseId: 202,
                body: 'Fixed in latest commit!',
                createdAt: '2026-12-30T11:00:00Z',
                author: { __typename: 'User', login: 'alice' },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in replyRes))
  assert.equal(replyRes.ok, true)
  assert.equal(replyRes.threadId, 'PRRT_kwDO_1')
  assert.equal(replyRes.comment.id, 'PRRC_new')
  assert.equal(replyRes.comment.author, 'alice')
  assert.ok(capturedReplyArgs[0]?.includes('threadId=PRRT_kwDO_1'))
  assert.ok(capturedReplyArgs[0]?.includes('body=Fixed in latest commit!'))

  // Resolve and unresolve mutations
  const capturedResolveQueries: string[] = []
  const resolveExec: ExecCommandFn = withLocalGitExec(async (_bin, _cwd, args) => {
    const queryArg = args.find((a) => a.startsWith('query=')) ?? ''
    capturedResolveQueries.push(queryArg)
    const isUnresolve = queryArg.includes('unresolveReviewThread')
    return {
      stdout: JSON.stringify({
        data: isUnresolve
          ? { unresolveReviewThread: { thread: { id: 'PRRT_kwDO_1', isResolved: false } } }
          : { resolveReviewThread: { thread: { id: 'PRRT_kwDO_1', isResolved: true } } },
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    }
  })

  const resolvedRes = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    resolved: true,
    allowHostPaths: true,
    exec: resolveExec,
  })
  assert.ok(!('error' in resolvedRes))
  assert.equal(resolvedRes.isResolved, true)
  assert.match(capturedResolveQueries[0] ?? '', /resolveReviewThread/)

  const unresolvedRes = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    resolved: false,
    allowHostPaths: true,
    exec: resolveExec,
  })
  assert.ok(!('error' in unresolvedRes))
  assert.equal(unresolvedRes.isResolved, false)
  assert.match(capturedResolveQueries[1] ?? '', /unresolveReviewThread/)

  // Insufficient write scope returns 403 GH_INSUFFICIENT_SCOPE
  const scopeErr = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    resolved: true,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: JSON.stringify({
        errors: [{ message: 'Resource not accessible by personal access token (HTTP 403)' }],
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok('error' in scopeErr)
  assert.equal(scopeErr.status, 403)
  assert.equal(scopeErr.code, 'GH_INSUFFICIENT_SCOPE')

  // `missing required scopes` must classify as 403 GH_INSUFFICIENT_SCOPE, not 401 GH_UNAUTHENTICATED
  const missingScopeReplyErr = await replyToPrReviewThread({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    body: 'Thanks!',
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: '',
      stderr: 'Your authentication token is missing required scopes [repo]',
      exitCode: 1,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok('error' in missingScopeReplyErr)
  assert.equal(missingScopeReplyErr.status, 403)
  assert.equal(missingScopeReplyErr.code, 'GH_INSUFFICIENT_SCOPE')

  const missingScopeResolveErr = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_kwDO_1',
    resolved: true,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: '',
      stderr: 'missing required scopes: write:discussion',
      exitCode: 1,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok('error' in missingScopeResolveErr)
  assert.equal(missingScopeResolveErr.status, 403)
  assert.equal(missingScopeResolveErr.code, 'GH_INSUFFICIENT_SCOPE')

  // Verify route admin gating & readonly_debug exclusion
  assert.equal(workspaceRoutes['fs/pr-review-threads']?.admin, undefined)
  assert.equal(workspaceRoutes['fs/pr-review-reply']?.admin, true)
  assert.equal(workspaceRoutes['fs/pr-review-resolve']?.admin, true)
  assert.equal(READONLY_DEBUG_ALLOWED_ROUTES.has('fs/pr-review-threads'), false)
  assert.equal(READONLY_DEBUG_ALLOWED_ROUTES.has('fs/pr-review-reply'), false)
  assert.equal(READONLY_DEBUG_ALLOWED_ROUTES.has('fs/pr-review-resolve'), false)
})

test('listPrReviewThreads enforces project repo boundary and surfaces truncation flags', async (t) => {
  const parentRepo = makeTempDir(t, 'sa-git-pr-parent-')
  initRepo(parentRepo)
  const subProject = join(parentRepo, 'packages', 'subapp')
  mkdirSync(subProject, { recursive: true })

  // Non-admin user whose registered project is a subdirectory of a parent git repo
  // must be rejected with 403 CUSTOM_PATH_FORBIDDEN.
  const boundaryRes = await listPrReviewThreads({
    path: subProject,
    projects: [{ name: 'subapp', kind: 'local', path: subProject }],
    allowHostPaths: false,
    exec: async () => {
      throw new Error('gh should not be invoked when repo boundary check fails')
    },
  })
  assert.ok('error' in boundaryRes)
  assert.equal(boundaryRes.status, 403)
  assert.equal(boundaryRes.code, 'CUSTOM_PATH_FORBIDDEN')

  // Truncated comments and 5-page cap surface truncated=true
  let gqlCalls = 0
  const truncRes = await listPrReviewThreads({
    path: parentRepo,
    allowHostPaths: true,
    exec: async (_bin, _cwd, args) => {
      if (args[0] === 'pr' && args[1] === 'view') {
        return {
          stdout: JSON.stringify({
            number: 99,
            url: 'https://github.com/acme/repo/pull/99',
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      gqlCalls++
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 99,
                url: 'https://github.com/acme/repo/pull/99',
                reviewThreads: {
                  pageInfo: { hasNextPage: true, endCursor: `CUR_${gqlCalls}` },
                  nodes: [
                    {
                      id: `PRRT_${gqlCalls}`,
                      path: 'src/a.ts',
                      line: gqlCalls,
                      isResolved: false,
                      isOutdated: false,
                      comments: {
                        pageInfo: { hasNextPage: gqlCalls === 1 },
                        nodes: [
                          {
                            id: `C_${gqlCalls}`,
                            body: 'Needs fix',
                            createdAt: '2026-12-30T10:00:00Z',
                            author: { __typename: 'User', login: 'alice' },
                          },
                        ],
                      },
                    },
                  ],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    },
  })
  assert.ok(!('error' in truncRes))
  assert.equal(gqlCalls, 5)
  assert.equal(truncRes.truncated, true)
  assert.equal(truncRes.threads[0]?.commentsTruncated, true)
  assert.equal(truncRes.threads[1]?.commentsTruncated, undefined)
})

test('replyToPrReviewThread and setPrReviewThreadResolved verify threadId repo and PR ownership', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-pr-ownership-')
  initRepo(repoDir)
  git(repoDir, ['remote', 'add', 'origin', 'https://github.com/acme/superagent.git'])

  // Mismatched repository is rejected with 403 THREAD_REPO_MISMATCH
  const mismatchRepo = await replyToPrReviewThread({
    path: repoDir,
    threadId: 'PRRT_other_repo',
    body: 'Hello',
    prNumber: 12,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      const query = args.find((a) => a.startsWith('query=')) ?? ''
      assert.match(query, /PullRequestReviewThread/)
      return {
        stdout: JSON.stringify({
          data: {
            node: {
              id: 'PRRT_other_repo',
              pullRequest: {
                number: 12,
                repository: { nameWithOwner: 'evil/other-repo' },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok('error' in mismatchRepo)
  assert.equal(mismatchRepo.status, 403)
  assert.equal(mismatchRepo.code, 'THREAD_REPO_MISMATCH')

  // Mismatched PR number is rejected with 403 THREAD_REPO_MISMATCH
  const mismatchPr = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_other_pr',
    resolved: true,
    prNumber: 12,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: JSON.stringify({
        data: {
          node: {
            id: 'PRRT_other_pr',
            pullRequest: {
              number: 999,
              repository: { nameWithOwner: 'acme/superagent' },
            },
          },
        },
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok('error' in mismatchPr)
  assert.equal(mismatchPr.status, 403)
  assert.equal(mismatchPr.code, 'THREAD_REPO_MISMATCH')

  // Matching repository and PR number proceeds to mutation
  let callIdx = 0
  const matched = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_ok',
    resolved: true,
    prNumber: 12,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => {
      callIdx++
      if (callIdx === 1) {
        return {
          stdout: JSON.stringify({
            data: {
              node: {
                id: 'PRRT_ok',
                pullRequest: {
                  number: 12,
                  repository: { nameWithOwner: 'acme/superagent' },
                },
              },
            },
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      return {
        stdout: JSON.stringify({
          data: { resolveReviewThread: { thread: { id: 'PRRT_ok', isResolved: true } } },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in matched))
  assert.equal(matched.isResolved, true)
  assert.equal(callIdx, 2)
})

test('listPrReviewThreads resolves GitHub origin locally when prNumber is known and caches thread ownership for reply and resolve', async (t) => {
  const repoDir = makeTempDir(t, 'sa-git-pr-local-cache-')
  initRepo(repoDir)
  git(repoDir, ['remote', 'add', 'origin', 'git@github.com:50ways2sayhard/superagent.git'])

  const listCalls: string[][] = []
  const listRes = await listPrReviewThreads({
    path: repoDir,
    prNumber: 142,
    allowHostPaths: true,
    exec: withLocalGitExec(async (binary, _cwd, args) => {
      assert.equal(binary, 'gh')
      listCalls.push(args)
      assert.notEqual(
        args[0],
        'pr',
        'gh pr view must be skipped when prNumber and GitHub origin are known',
      )
      assert.equal(args[0], 'api')
      assert.equal(args[1], 'graphql')
      assert.ok(args.includes('owner=50ways2sayhard'))
      assert.ok(args.includes('name=superagent'))
      assert.ok(args.includes('prNumber=142'))
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 142,
                url: 'https://github.com/50ways2sayhard/superagent/pull/142',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [
                    {
                      id: 'PRRT_cached_1',
                      path: 'src/hub/shared/git-actions.ts',
                      line: 1563,
                      originalLine: 1563,
                      diffSide: 'RIGHT',
                      isResolved: false,
                      isOutdated: false,
                      comments: {
                        nodes: [
                          {
                            id: 'PRRC_cached_1',
                            body: 'Skip redundant gh pr view call.',
                            createdAt: '2026-12-30T10:00:00Z',
                            author: { __typename: 'User', login: 'reviewer' },
                          },
                        ],
                      },
                    },
                  ],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })

  assert.ok(!('error' in listRes))
  assert.equal(listCalls.length, 1)
  assert.equal(listRes.prNumber, 142)
  assert.equal(listRes.prUrl, 'https://github.com/50ways2sayhard/superagent/pull/142')
  assert.equal(listRes.threads.length, 1)
  assert.equal(listRes.threads[0]?.id, 'PRRT_cached_1')

  // Replying to a thread returned by listPrReviewThreads skips ownership query (1 gh call)
  const replyCalls: string[][] = []
  const replyRes = await replyToPrReviewThread({
    path: repoDir,
    threadId: 'PRRT_cached_1',
    body: 'Done!',
    prNumber: 142,
    allowHostPaths: true,
    exec: withLocalGitExec(async (binary, _cwd, args) => {
      assert.equal(binary, 'gh')
      replyCalls.push(args)
      const query = args.find((a) => a.startsWith('query=')) ?? ''
      assert.match(query, /addPullRequestReviewThreadReply/)
      return {
        stdout: JSON.stringify({
          data: {
            addPullRequestReviewThreadReply: {
              comment: {
                id: 'PRRC_reply_1',
                body: 'Done!',
                createdAt: '2026-12-30T10:05:00Z',
                author: { __typename: 'User', login: 'alice' },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in replyRes))
  assert.equal(replyCalls.length, 1)
  assert.equal(replyRes.comment.id, 'PRRC_reply_1')

  // Resolving the same cached thread also skips ownership query (1 gh call)
  const resolveCalls: string[][] = []
  const resolveRes = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_cached_1',
    resolved: true,
    prNumber: 142,
    allowHostPaths: true,
    exec: withLocalGitExec(async (binary, _cwd, args) => {
      assert.equal(binary, 'gh')
      resolveCalls.push(args)
      const query = args.find((a) => a.startsWith('query=')) ?? ''
      assert.match(query, /resolveReviewThread/)
      return {
        stdout: JSON.stringify({
          data: {
            resolveReviewThread: {
              thread: { id: 'PRRT_cached_1', isResolved: true },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in resolveRes))
  assert.equal(resolveCalls.length, 1)
  assert.equal(resolveRes.isResolved, true)

  // An uncached thread verified during reply is cached for a subsequent resolve
  const uncachedReplyCalls: string[][] = []
  const uncachedReply = await replyToPrReviewThread({
    path: repoDir,
    threadId: 'PRRT_uncached_2',
    body: 'Verified via GraphQL',
    prNumber: 142,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      uncachedReplyCalls.push(args)
      const query = args.find((a) => a.startsWith('query=')) ?? ''
      if (query.includes('... on PullRequestReviewThread')) {
        return {
          stdout: JSON.stringify({
            data: {
              node: {
                id: 'PRRT_uncached_2',
                pullRequest: {
                  number: 142,
                  repository: { nameWithOwner: '50ways2sayhard/superagent' },
                },
              },
            },
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      return {
        stdout: JSON.stringify({
          data: {
            addPullRequestReviewThreadReply: {
              comment: {
                id: 'PRRC_reply_2',
                body: 'Verified via GraphQL',
                createdAt: '2026-12-30T10:10:00Z',
                author: { __typename: 'User', login: 'alice' },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in uncachedReply))
  assert.equal(uncachedReplyCalls.length, 2)

  const cachedResolveAfterVerifyCalls: string[][] = []
  const cachedResolveAfterVerify = await setPrReviewThreadResolved({
    path: repoDir,
    threadId: 'PRRT_uncached_2',
    resolved: true,
    prNumber: 142,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      cachedResolveAfterVerifyCalls.push(args)
      const query = args.find((a) => a.startsWith('query=')) ?? ''
      assert.match(query, /resolveReviewThread/)
      return {
        stdout: JSON.stringify({
          data: {
            resolveReviewThread: {
              thread: { id: 'PRRT_uncached_2', isResolved: true },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in cachedResolveAfterVerify))
  assert.equal(cachedResolveAfterVerifyCalls.length, 1)
})

test('listPrReviewThreads falls back to gh pr view for non-GitHub remotes and null fork pullRequest, and preserves THREAD_REPO_MISMATCH', async (t) => {
  // 1. Non-GitHub origin remote falls back to gh pr view even when prNumber is passed
  const gitlabRepo = makeTempDir(t, 'sa-git-pr-non-github-')
  initRepo(gitlabRepo)
  git(gitlabRepo, ['remote', 'add', 'origin', 'https://gitlab.com/acme/superagent.git'])

  const nonGithubCalls: string[][] = []
  const nonGithubRes = await listPrReviewThreads({
    path: gitlabRepo,
    prNumber: 77,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      nonGithubCalls.push(args)
      if (args[0] === 'pr' && args[1] === 'view') {
        return {
          stdout: JSON.stringify({
            number: 77,
            url: 'https://github.com/acme/superagent/pull/77',
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 77,
                url: 'https://github.com/acme/superagent/pull/77',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in nonGithubRes))
  assert.equal(nonGithubCalls.length, 2)
  assert.equal(nonGithubCalls[0]?.[0], 'pr')
  assert.equal(nonGithubCalls[0]?.[1], 'view')
  assert.equal(nonGithubRes.prUrl, 'https://github.com/acme/superagent/pull/77')

  // 2. Fork origin where local owner/name returns pullRequest: null falls back to gh pr view
  const forkRepo = makeTempDir(t, 'sa-git-pr-fork-fallback-')
  initRepo(forkRepo)
  git(forkRepo, ['remote', 'add', 'origin', 'https://github.com/contributor/superagent.git'])

  const forkCalls: string[][] = []
  const forkRes = await listPrReviewThreads({
    path: forkRepo,
    prNumber: 88,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      forkCalls.push(args)
      if (args[0] === 'api' && args[1] === 'graphql' && args.includes('owner=contributor')) {
        return {
          stdout: JSON.stringify({
            data: {
              repository: {
                pullRequest: null,
              },
            },
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      if (args[0] === 'pr' && args[1] === 'view') {
        return {
          stdout: JSON.stringify({
            number: 88,
            url: 'https://github.com/upstream/superagent/pull/88',
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      assert.ok(args.includes('owner=upstream'))
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 88,
                url: 'https://github.com/upstream/superagent/pull/88',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [
                    {
                      id: 'PRRT_upstream_1',
                      path: 'src/index.ts',
                      line: 10,
                      isResolved: false,
                      isOutdated: false,
                      comments: { nodes: [] },
                    },
                  ],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in forkRes))
  assert.equal(forkCalls.length, 3)
  assert.equal(forkCalls[1]?.[0], 'pr')
  assert.equal(forkCalls[1]?.[1], 'view')
  assert.equal(forkRes.prUrl, 'https://github.com/upstream/superagent/pull/88')
  assert.equal(forkRes.threads.length, 1)

  // 3. Cached thread still enforces THREAD_REPO_MISMATCH if requested prNumber or origin repo mismatches
  const cachedRepo = makeTempDir(t, 'sa-git-pr-mismatch-cache-')
  initRepo(cachedRepo)
  git(cachedRepo, ['remote', 'add', 'origin', 'https://github.com/acme/superagent.git'])

  const seedRes = await listPrReviewThreads({
    path: cachedRepo,
    prNumber: 55,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: JSON.stringify({
        data: {
          repository: {
            pullRequest: {
              number: 55,
              url: 'https://github.com/acme/superagent/pull/55',
              reviewThreads: {
                pageInfo: { hasNextPage: false, endCursor: null },
                nodes: [
                  {
                    id: 'PRRT_seed_55',
                    path: 'src/a.ts',
                    line: 1,
                    isResolved: false,
                    isOutdated: false,
                    comments: { nodes: [] },
                  },
                ],
              },
            },
          },
        },
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok(!('error' in seedRes))

  // Mismatched expectedPrNumber must NOT use cache and must return 403 THREAD_REPO_MISMATCH
  const wrongPrErr = await setPrReviewThreadResolved({
    path: cachedRepo,
    threadId: 'PRRT_seed_55',
    resolved: true,
    prNumber: 99,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: JSON.stringify({
        data: {
          node: {
            id: 'PRRT_seed_55',
            pullRequest: {
              number: 55,
              repository: { nameWithOwner: 'acme/superagent' },
            },
          },
        },
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok('error' in wrongPrErr)
  assert.equal(wrongPrErr.status, 403)
  assert.equal(wrongPrErr.code, 'THREAD_REPO_MISMATCH')

  // Changing origin remote to another GitHub repo must invalidate cache match and return 403 THREAD_REPO_MISMATCH
  git(cachedRepo, ['remote', 'set-url', 'origin', 'https://github.com/other/superagent.git'])
  const wrongRepoErr = await replyToPrReviewThread({
    path: cachedRepo,
    threadId: 'PRRT_seed_55',
    body: 'Should fail after origin change',
    prNumber: 55,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: JSON.stringify({
        data: {
          node: {
            id: 'PRRT_seed_55',
            pullRequest: {
              number: 55,
              repository: { nameWithOwner: 'acme/superagent' },
            },
          },
        },
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok('error' in wrongRepoErr)
  assert.equal(wrongRepoErr.status, 403)
  assert.equal(wrongRepoErr.code, 'THREAD_REPO_MISMATCH')
})

test('PR thread ownership enforces checks on GHES/SSH-alias remotes, scopes cache by hostname, rejects spoofed hosts, uses injected exec, and respects gh-resolved', async (t) => {
  // 1. GHES and SSH alias remotes MUST NOT fail-open when prNumber is omitted
  for (const remoteUrl of [
    'https://ghe.corp.internal/acme/superagent.git',
    'git@github-work:acme/superagent.git',
  ]) {
    const repoDir = makeTempDir(t, 'sa-git-pr-ghes-ownership-')
    initRepo(repoDir)
    git(repoDir, ['remote', 'add', 'origin', remoteUrl])

    let ownershipQueried = false
    const errRes = await replyToPrReviewThread({
      path: repoDir,
      threadId: 'PRRT_ghes_mismatch',
      body: 'Should verify ownership',
      allowHostPaths: true,
      exec: withLocalGitExec(async (_bin, _cwd, args) => {
        const query = args.find((a) => a.startsWith('query=')) ?? ''
        assert.match(query, /PullRequestReviewThread/)
        ownershipQueried = true
        return {
          stdout: JSON.stringify({
            data: {
              node: {
                id: 'PRRT_ghes_mismatch',
                pullRequest: {
                  number: 10,
                  url: 'https://ghe.corp.internal/other/repo/pull/10',
                  repository: { nameWithOwner: 'other/repo' },
                },
              },
            },
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }),
    })
    assert.equal(ownershipQueried, true, `ownership query must run for ${remoteUrl}`)
    assert.ok('error' in errRes)
    assert.equal(errRes.status, 403)
    assert.equal(errRes.code, 'THREAD_REPO_MISMATCH')
  }

  // 2. Spoofed hosts (github.evil.com, github.com.evil.com) must NOT be treated as GitHub hosts for local fast-path
  for (const evilRemote of [
    'https://github.evil.com/acme/superagent.git',
    'https://github.com.evil.com/acme/superagent.git',
  ]) {
    const repoDir = makeTempDir(t, 'sa-git-pr-spoofed-host-')
    initRepo(repoDir)
    git(repoDir, ['remote', 'add', 'origin', evilRemote])

    const ghCalls: string[][] = []
    const res = await listPrReviewThreads({
      path: repoDir,
      prNumber: 41,
      allowHostPaths: true,
      exec: withLocalGitExec(async (_bin, _cwd, args) => {
        ghCalls.push(args)
        if (args[0] === 'pr' && args[1] === 'view') {
          return {
            stdout: JSON.stringify({
              number: 41,
              url: 'https://github.com/acme/superagent/pull/41',
            }),
            stderr: '',
            exitCode: 0,
            timedOut: false,
            enoent: false,
          }
        }
        return {
          stdout: JSON.stringify({
            data: {
              repository: {
                pullRequest: {
                  number: 41,
                  url: 'https://github.com/acme/superagent/pull/41',
                  reviewThreads: {
                    pageInfo: { hasNextPage: false, endCursor: null },
                    nodes: [],
                  },
                },
              },
            },
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }),
    })
    assert.ok(!('error' in res))
    assert.equal(ghCalls.length, 2, `spoofed remote ${evilRemote} must fall back to gh pr view`)
    assert.equal(ghCalls[0]?.[0], 'pr')
    assert.equal(ghCalls[0]?.[1], 'view')
  }

  // 3. Switching origin hostname (same owner/repo & prNumber) must miss cache and re-verify ownership
  const hostSwitchRepo = makeTempDir(t, 'sa-git-pr-host-switch-')
  initRepo(hostSwitchRepo)
  git(hostSwitchRepo, ['remote', 'add', 'origin', 'https://github.com/acme/superagent.git'])

  const seedHostRes = await listPrReviewThreads({
    path: hostSwitchRepo,
    prNumber: 60,
    allowHostPaths: true,
    exec: withLocalGitExec(async () => ({
      stdout: JSON.stringify({
        data: {
          repository: {
            pullRequest: {
              number: 60,
              url: 'https://github.com/acme/superagent/pull/60',
              reviewThreads: {
                pageInfo: { hasNextPage: false, endCursor: null },
                nodes: [
                  {
                    id: 'PRRT_host_60',
                    path: 'src/a.ts',
                    line: 1,
                    isResolved: false,
                    isOutdated: false,
                    comments: { nodes: [] },
                  },
                ],
              },
            },
          },
        },
      }),
      stderr: '',
      exitCode: 0,
      timedOut: false,
      enoent: false,
    })),
  })
  assert.ok(!('error' in seedHostRes))

  git(hostSwitchRepo, [
    'remote',
    'set-url',
    'origin',
    'https://ghe.corp.internal/acme/superagent.git',
  ])
  const switchedGhCalls: string[][] = []
  const switchedRes = await setPrReviewThreadResolved({
    path: hostSwitchRepo,
    threadId: 'PRRT_host_60',
    resolved: true,
    prNumber: 60,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      switchedGhCalls.push(args)
      const query = args.find((a) => a.startsWith('query=')) ?? ''
      if (query.includes('... on PullRequestReviewThread')) {
        return {
          stdout: JSON.stringify({
            data: {
              node: {
                id: 'PRRT_host_60',
                pullRequest: {
                  number: 60,
                  url: 'https://ghe.corp.internal/acme/superagent/pull/60',
                  repository: { nameWithOwner: 'acme/superagent' },
                },
              },
            },
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      return {
        stdout: JSON.stringify({
          data: { resolveReviewThread: { thread: { id: 'PRRT_host_60', isResolved: true } } },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in switchedRes))
  assert.equal(
    switchedGhCalls.length,
    2,
    'changing origin hostname must miss ownership cache and re-run ownership query',
  )

  // 4. Explicit GH_HOST allows GHES fast-path, and injected exec handles git remote resolution
  const injectedRepo = makeTempDir(t, 'sa-git-pr-injected-run-')
  initRepo(injectedRepo)
  const prevGhHost = process.env.GH_HOST
  process.env.GH_HOST = 'ghe.corp.internal'
  t.after(() => {
    if (prevGhHost === undefined) delete process.env.GH_HOST
    else process.env.GH_HOST = prevGhHost
  })

  const injectedCalls: Array<{ binary: string; args: string[] }> = []
  const injectedRes = await listPrReviewThreads({
    path: injectedRepo,
    prNumber: 73,
    allowHostPaths: true,
    exec: async (binary, _cwd, args) => {
      injectedCalls.push({ binary, args })
      if (binary === 'git' && args[0] === 'remote' && args[1] === 'get-url') {
        return {
          stdout: 'https://ghe.corp.internal/corp/platform.git\n',
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      if (binary === 'git' && args[0] === 'config') {
        return { stdout: '', stderr: '', exitCode: 1, timedOut: false, enoent: false }
      }
      assert.equal(binary, 'gh')
      assert.equal(args[0], 'api')
      assert.ok(args.includes('owner=corp'))
      assert.ok(args.includes('name=platform'))
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 73,
                url: 'https://ghe.corp.internal/corp/platform/pull/73',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    },
  })
  assert.ok(!('error' in injectedRes))
  assert.equal(
    injectedCalls.some((c) => c.binary === 'git' && c.args[0] === 'remote'),
    true,
    'resolveLocalOriginOwnerRepo must use injected exec',
  )
  assert.equal(
    injectedCalls.filter((c) => c.binary === 'gh').length,
    1,
    'GH_HOST matching remote should use single-call GraphQL fast-path',
  )

  // 5. Fork with gh repo set-default pointing to upstream (remote.upstream.gh-resolved = base) skips origin fast-path
  const defaultUpstreamRepo = makeTempDir(t, 'sa-git-pr-gh-resolved-')
  initRepo(defaultUpstreamRepo)
  git(defaultUpstreamRepo, [
    'remote',
    'add',
    'origin',
    'https://github.com/fork-user/superagent.git',
  ])
  git(defaultUpstreamRepo, [
    'remote',
    'add',
    'upstream',
    'https://github.com/upstream-org/superagent.git',
  ])
  git(defaultUpstreamRepo, ['config', 'remote.upstream.gh-resolved', 'base'])

  const ghResolvedCalls: string[][] = []
  const ghResolvedRes = await listPrReviewThreads({
    path: defaultUpstreamRepo,
    prNumber: 12,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      ghResolvedCalls.push(args)
      if (args[0] === 'pr' && args[1] === 'view') {
        return {
          stdout: JSON.stringify({
            number: 12,
            url: 'https://github.com/upstream-org/superagent/pull/12',
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      assert.ok(
        args.includes('owner=upstream-org'),
        'must query upstream-org via gh pr view rather than hitting same-number PR on fork origin',
      )
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 12,
                url: 'https://github.com/upstream-org/superagent/pull/12',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in ghResolvedRes))
  assert.equal(ghResolvedCalls.length, 2)
  assert.equal(ghResolvedCalls[0]?.[0], 'pr')
  assert.equal(ghResolvedCalls[0]?.[1], 'view')
  assert.equal(ghResolvedRes.prUrl, 'https://github.com/upstream-org/superagent/pull/12')

  // 6. Dotted remote names with gh-resolved (e.g. remote.my.upstream.gh-resolved = base) also skip origin fast-path
  const dottedRemoteRepo = makeTempDir(t, 'sa-git-pr-gh-resolved-dotted-')
  initRepo(dottedRemoteRepo)
  git(dottedRemoteRepo, ['remote', 'add', 'origin', 'https://github.com/fork-user/superagent.git'])
  git(dottedRemoteRepo, [
    'remote',
    'add',
    'my.upstream',
    'https://github.com/upstream-org/superagent.git',
  ])
  git(dottedRemoteRepo, ['config', 'remote.my.upstream.gh-resolved', 'base'])

  const dottedCalls: string[][] = []
  const dottedRes = await listPrReviewThreads({
    path: dottedRemoteRepo,
    prNumber: 15,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      dottedCalls.push(args)
      if (args[0] === 'pr' && args[1] === 'view') {
        return {
          stdout: JSON.stringify({
            number: 15,
            url: 'https://github.com/upstream-org/superagent/pull/15',
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      assert.ok(
        args.includes('owner=upstream-org'),
        'dotted remote name with gh-resolved=base must fall back to gh pr view',
      )
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 15,
                url: 'https://github.com/upstream-org/superagent/pull/15',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in dottedRes))
  assert.equal(dottedCalls.length, 2)
  assert.equal(dottedCalls[0]?.[0], 'pr')
  assert.equal(dottedCalls[0]?.[1], 'view')

  // 7. Authority userinfo with multiple '@' strips up to the last '@' per RFC 3986
  const multiAtGithubRepo = makeTempDir(t, 'sa-git-pr-multi-at-github-')
  initRepo(multiAtGithubRepo)
  git(multiAtGithubRepo, [
    'remote',
    'add',
    'origin',
    'https://user@corp.com:token@github.com/acme/superagent.git',
  ])

  const multiAtGithubCalls: string[][] = []
  const multiAtGithubRes = await listPrReviewThreads({
    path: multiAtGithubRepo,
    prNumber: 21,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      multiAtGithubCalls.push(args)
      assert.equal(args[0], 'api')
      assert.equal(args[1], 'graphql')
      assert.ok(args.includes('owner=acme'))
      assert.ok(args.includes('name=superagent'))
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 21,
                url: 'https://github.com/acme/superagent/pull/21',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in multiAtGithubRes))
  assert.equal(
    multiAtGithubCalls.length,
    1,
    'multi-@ userinfo pointing to github.com should normalize host to github.com and use fast-path',
  )

  const multiAtSpoofRepo = makeTempDir(t, 'sa-git-pr-multi-at-spoof-')
  initRepo(multiAtSpoofRepo)
  git(multiAtSpoofRepo, [
    'remote',
    'add',
    'origin',
    'https://user@github.com@evil.com/acme/superagent.git',
  ])

  const multiAtSpoofCalls: string[][] = []
  const multiAtSpoofRes = await listPrReviewThreads({
    path: multiAtSpoofRepo,
    prNumber: 22,
    allowHostPaths: true,
    exec: withLocalGitExec(async (_bin, _cwd, args) => {
      multiAtSpoofCalls.push(args)
      if (args[0] === 'pr' && args[1] === 'view') {
        return {
          stdout: JSON.stringify({
            number: 22,
            url: 'https://github.com/acme/superagent/pull/22',
          }),
          stderr: '',
          exitCode: 0,
          timedOut: false,
          enoent: false,
        }
      }
      return {
        stdout: JSON.stringify({
          data: {
            repository: {
              pullRequest: {
                number: 22,
                url: 'https://github.com/acme/superagent/pull/22',
                reviewThreads: {
                  pageInfo: { hasNextPage: false, endCursor: null },
                  nodes: [],
                },
              },
            },
          },
        }),
        stderr: '',
        exitCode: 0,
        timedOut: false,
        enoent: false,
      }
    }),
  })
  assert.ok(!('error' in multiAtSpoofRes))
  assert.equal(
    multiAtSpoofCalls.length,
    2,
    'multi-@ userinfo pointing to evil.com must normalize host to evil.com and fall back to gh pr view',
  )
  assert.equal(multiAtSpoofCalls[0]?.[0], 'pr')
  assert.equal(multiAtSpoofCalls[0]?.[1], 'view')
})
