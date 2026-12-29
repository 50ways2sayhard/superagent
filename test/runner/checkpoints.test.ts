import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import {
  CHECKPOINT_REF_PREFIX,
  captureGitCheckpoint,
  deleteGitCheckpointRefs,
  rewindGitCheckpoint,
} from '../../src/adapters/runner/checkpoints.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type { CheckpointCaptured, Outcome } from '../../src/protocol/assignment.ts'
import { ScriptedAgent } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

function git(cwd: string, ...args: string[]): string {
  return execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8' }).trim()
}

function initRepo(prefix: string): string {
  const dir = tempDir(prefix)
  git(dir, 'init')
  git(dir, 'config', 'user.email', 'dev@example.com')
  git(dir, 'config', 'user.name', 'Dev')
  writeFileSync(join(dir, '.gitignore'), 'node_modules/\ndist/\n*.log\n')
  writeFileSync(join(dir, 'tracked.txt'), 'v1\n')
  writeFileSync(join(dir, 'keep.txt'), 'keep\n')
  git(dir, 'add', '-A')
  git(dir, 'commit', '-m', 'initial')
  return dir
}

test('captureGitCheckpoint captures staged, unstaged, and untracked files without altering git log, status, branch, or stash', async () => {
  const repo = initRepo('sa-cp-clean-')
  // Create a stash entry to prove stash list is untouched.
  writeFileSync(join(repo, 'tracked.txt'), 'stashed-change\n')
  git(repo, 'stash', 'push', '-m', 'user-stash')

  // Prepare mixed working tree state: staged edit, unstaged edit, untracked file, ignored artifact.
  writeFileSync(join(repo, 'staged.txt'), 'staged-v1\n')
  git(repo, 'add', 'staged.txt')
  writeFileSync(join(repo, 'tracked.txt'), 'unstaged-v2\n')
  writeFileSync(join(repo, 'untracked.txt'), 'untracked-v1\n')
  mkdirSync(join(repo, 'node_modules/pkg'), { recursive: true })
  writeFileSync(join(repo, 'node_modules/pkg/index.js'), 'module.exports = 1\n')

  const logBefore = git(repo, 'log', '--oneline')
  const statusBefore = git(repo, 'status', '--porcelain')
  const branchBefore = git(repo, 'branch', '--list')
  const stashBefore = git(repo, 'stash', 'list')
  const headBefore = git(repo, 'rev-parse', 'HEAD')

  const cp = await captureGitCheckpoint({
    dir: repo,
    ticketId: 'T-1234abcd',
    kind: 'turn',
  })
  assert.ok(cp)
  assert.ok(cp.ref.startsWith(CHECKPOINT_REF_PREFIX))
  assert.equal(git(repo, 'rev-parse', cp.ref), cp.commitSha)

  // Verify zero mutation of user's Git state.
  assert.equal(git(repo, 'log', '--oneline'), logBefore)
  assert.equal(git(repo, 'status', '--porcelain'), statusBefore)
  assert.equal(git(repo, 'branch', '--list'), branchBefore)
  assert.equal(git(repo, 'stash', 'list'), stashBefore)
  assert.equal(git(repo, 'rev-parse', 'HEAD'), headBefore)

  // Verify ignored files were NOT included in the checkpoint tree.
  const treeFiles = git(repo, 'ls-tree', '-r', '--name-only', cp.ref).split('\n')
  assert.ok(treeFiles.includes('staged.txt'))
  assert.ok(treeFiles.includes('tracked.txt'))
  assert.ok(treeFiles.includes('untracked.txt'))
  assert.ok(!treeFiles.some((f) => f.startsWith('node_modules/')))
})

test('rewindGitCheckpoint restores modified/deleted files, removes post-checkpoint untracked files, and preserves .gitignore artifacts', async () => {
  const repo = initRepo('sa-cp-rewind-')
  mkdirSync(join(repo, 'node_modules/pkg'), { recursive: true })
  writeFileSync(join(repo, 'node_modules/pkg/index.js'), 'ignored-dep\n')
  writeFileSync(join(repo, 'untracked-before.txt'), 'before\n')

  const cp = await captureGitCheckpoint({
    dir: repo,
    ticketId: 'T-abcd1234',
    kind: 'turn',
  })
  assert.ok(cp)

  // Simulate a broken agent turn: modify tracked, delete keep.txt, add new untracked files & dir, and add ignored dist/.
  writeFileSync(join(repo, 'tracked.txt'), 'broken-by-agent\n')
  rmSync(join(repo, 'keep.txt'))
  mkdirSync(join(repo, 'newdir'), { recursive: true })
  writeFileSync(join(repo, 'newdir/extra.ts'), 'export const bad = true\n')
  mkdirSync(join(repo, 'dist'), { recursive: true })
  writeFileSync(join(repo, 'dist/bundle.js'), 'compiled\n')

  const headBefore = git(repo, 'rev-parse', 'HEAD')
  const logBefore = git(repo, 'log', '--oneline')

  const res = await rewindGitCheckpoint({ workspaceDir: repo, ref: cp.ref })
  assert.deepEqual(res, { ok: true })

  // Tracked modified & deleted files restored; pre-checkpoint untracked restored.
  assert.equal(readFileSync(join(repo, 'tracked.txt'), 'utf8'), 'v1\n')
  assert.equal(readFileSync(join(repo, 'keep.txt'), 'utf8'), 'keep\n')
  assert.equal(readFileSync(join(repo, 'untracked-before.txt'), 'utf8'), 'before\n')

  // Post-checkpoint untracked files removed.
  assert.equal(existsSync(join(repo, 'newdir/extra.ts')), false)
  assert.equal(existsSync(join(repo, 'newdir')), false)

  // Ignored build/dependency folders preserved.
  assert.equal(readFileSync(join(repo, 'node_modules/pkg/index.js'), 'utf8'), 'ignored-dep\n')
  assert.equal(readFileSync(join(repo, 'dist/bundle.js'), 'utf8'), 'compiled\n')

  // Branch history unchanged.
  assert.equal(git(repo, 'rev-parse', 'HEAD'), headBefore)
  assert.equal(git(repo, 'log', '--oneline'), logBefore)

  // Delete ref cleanup works cleanly.
  await deleteGitCheckpointRefs({ workspaceDir: repo, refs: [cp.ref] })
  assert.throws(() => git(repo, 'rev-parse', '--verify', cp.ref))
})

test('Runner captures pre-turn checkpoint for write turns, records filesChanged, skips read-only turns, and handles non-Git workspaces', async () => {
  const repo = initRepo('sa-runner-cp-')
  const scratch = tempDir('sa-runner-nogit-')
  const workRoot = tempDir('sa-runner-work-')

  const startedMetas: { assignmentId: string; checkpoint?: CheckpointCaptured }[] = []
  const endedOutcomes: { assignmentId: string; outcome: Outcome }[] = []

  const agent = new ScriptedAgent((ctx) => {
    if (ctx.assignmentId === 'A-write-change') {
      writeFileSync(join(ctx.dir, 'tracked.txt'), 'edited-by-agent\n')
    }
    return [{ type: 'report', status: 'ready', summary: 'done' }]
  })

  const runner = new Runner({ agent, workRoot, scratchRoot: scratch })
  runner.attach({
    started(assignmentId, _ref, _who, meta) {
      startedMetas.push({ assignmentId, checkpoint: meta?.checkpoint })
    },
    accepted() {},
    report() {},
    ended(assignmentId, outcome) {
      endedOutcomes.push({ assignmentId, outcome })
    },
  })

  // 1. Write-capable turn that modifies a file -> checkpoint captured, filesChanged = true.
  runner.launch({
    assignmentId: 'A-write-change',
    ticketId: 'T-1',
    shortName: 't1',
    prompt: 'edit tracked.txt',
    context: [],
    workspace: { kind: 'local', name: 'repo', path: repo },
  })
  await runner.idle()

  const cp1 = startedMetas.find((m) => m.assignmentId === 'A-write-change')?.checkpoint
  const end1 = endedOutcomes.find((e) => e.assignmentId === 'A-write-change')?.outcome
  assert.ok(cp1)
  assert.equal(end1?.run?.checkpointId, cp1.id)
  assert.equal(end1?.run?.filesChanged, true)

  // 2. Write-capable turn that makes no edits -> checkpoint captured, filesChanged = false.
  runner.launch({
    assignmentId: 'A-write-noop',
    ticketId: 'T-1',
    shortName: 't1',
    prompt: 'check files',
    context: [],
    workspace: { kind: 'local', name: 'repo', path: repo },
  })
  await runner.idle()

  const cp2 = startedMetas.find((m) => m.assignmentId === 'A-write-noop')?.checkpoint
  const end2 = endedOutcomes.find((e) => e.assignmentId === 'A-write-noop')?.outcome
  assert.ok(cp2)
  assert.equal(end2?.run?.checkpointId, cp2.id)
  assert.equal(end2?.run?.filesChanged, false)

  // 3. Read-only review / plan turn -> checkpoint skipped.
  runner.launch({
    assignmentId: 'A-readonly',
    ticketId: 'T-1',
    shortName: 't1',
    prompt: 'review code',
    context: [],
    role: 'review',
    readOnly: true,
    workspace: { kind: 'local', name: 'repo', path: repo },
  })
  await runner.idle()

  const cp3 = startedMetas.find((m) => m.assignmentId === 'A-readonly')?.checkpoint
  assert.equal(cp3, undefined)

  // 4. Non-Git scratch workspace -> turn succeeds, checkpoint skipped.
  runner.launch({
    assignmentId: 'A-nogit',
    ticketId: 'T-2',
    shortName: 't2-scratch',
    prompt: 'do scratch work',
    context: [],
  })
  await runner.idle()

  const cp4 = startedMetas.find((m) => m.assignmentId === 'A-nogit')?.checkpoint
  const end4 = endedOutcomes.find((e) => e.assignmentId === 'A-nogit')?.outcome
  assert.equal(cp4, undefined)
  assert.equal(end4?.reason, 'turn_end')
})

test('Runner logs a warning and continues the turn if checkpoint capture fails', async () => {
  const repo = initRepo('sa-runner-cp-warn-')
  // Create a regular file at .git/refs/superagent so `git update-ref refs/superagent/checkpoints/...` fails.
  writeFileSync(join(repo, '.git', 'refs', 'superagent'), 'blocker\n')
  const workRoot = tempDir('sa-runner-work-warn-')

  const warnings: string[] = []
  const origWarn = console.warn
  console.warn = (...args: unknown[]) => {
    warnings.push(args.map(String).join(' '))
  }

  const startedMetas: { assignmentId: string; checkpoint?: CheckpointCaptured }[] = []
  const endedOutcomes: { assignmentId: string; outcome: Outcome }[] = []

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({ agent, workRoot })
  runner.attach({
    started(assignmentId, _ref, _who, meta) {
      startedMetas.push({ assignmentId, checkpoint: meta?.checkpoint })
    },
    accepted() {},
    report() {},
    ended(assignmentId, outcome) {
      endedOutcomes.push({ assignmentId, outcome })
    },
  })

  try {
    runner.launch({
      assignmentId: 'A-warn',
      ticketId: 'T-warn',
      shortName: 't-warn',
      prompt: 'do work',
      context: [],
      workspace: { kind: 'local', name: 'repo', path: repo },
    })
    await runner.idle()
  } finally {
    console.warn = origWarn
  }

  const cp = startedMetas.find((m) => m.assignmentId === 'A-warn')?.checkpoint
  const end = endedOutcomes.find((e) => e.assignmentId === 'A-warn')?.outcome
  assert.equal(cp, undefined)
  assert.equal(end?.reason, 'turn_end')
  assert.ok(
    warnings.some((w) => w.includes('checkpoint capture failed') && w.includes('T-warn')),
    `expected warn log mentioning checkpoint capture failure, got: ${JSON.stringify(warnings)}`,
  )
})
