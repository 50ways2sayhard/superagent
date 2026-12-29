import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import { workspaceRoutes } from '../../src/api/routes/workspace.ts'
import {
  commitGitChanges,
  createPr,
  getPrStatus,
  mergePr,
  pushGitBranch,
  revertGitFile,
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
