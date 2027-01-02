import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { chmodSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { delimiter, join } from 'node:path'
import { monitorEventLoopDelay } from 'node:perf_hooks'
import {
  CHECKPOINT_REF_PREFIX,
  captureGitCheckpoint,
  deleteGitCheckpointRefs,
  isValidCheckpointRef,
  rewindGitCheckpoint,
  runWithConcurrency,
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

test('rewindGitCheckpoint removes nested post-checkpoint files and empty parent directories while keeping non-empty and ignored directories intact', async () => {
  const repo = initRepo('sa-cp-nested-')
  mkdirSync(join(repo, 'shared/keep-dir'), { recursive: true })
  writeFileSync(join(repo, 'shared/keep-dir/existing.txt'), 'pre-checkpoint\n')
  mkdirSync(join(repo, 'shared/only-ignored'), { recursive: true })
  writeFileSync(join(repo, 'shared/only-ignored/debug.log'), 'ignored-log\n')
  mkdirSync(join(repo, 'dist/nested'), { recursive: true })
  writeFileSync(join(repo, 'dist/nested/bundle.js'), 'ignored-bundle\n')

  const cp = await captureGitCheckpoint({
    dir: repo,
    ticketId: 'T-nested',
    kind: 'turn',
  })
  assert.ok(cp)

  // Add deeply nested post-checkpoint files across multiple branches.
  mkdirSync(join(repo, 'deep/a/b/c'), { recursive: true })
  writeFileSync(join(repo, 'deep/a/b/c/file1.txt'), 'new1\n')
  writeFileSync(join(repo, 'deep/a/b/file2.txt'), 'new2\n')
  mkdirSync(join(repo, 'shared/keep-dir/post-turn/sub'), { recursive: true })
  writeFileSync(join(repo, 'shared/keep-dir/post-turn/sub/tmp.txt'), 'tmp\n')
  writeFileSync(join(repo, 'shared/only-ignored/post.txt'), 'post\n')

  const res = await rewindGitCheckpoint({ workspaceDir: repo, ref: cp.ref })
  assert.deepEqual(res, { ok: true })

  // All empty post-checkpoint directories are pruned bottom-up.
  assert.equal(existsSync(join(repo, 'deep')), false)
  assert.equal(existsSync(join(repo, 'shared/keep-dir/post-turn')), false)

  // Non-empty parent directories and .gitignore artifacts remain intact.
  assert.equal(readFileSync(join(repo, 'shared/keep-dir/existing.txt'), 'utf8'), 'pre-checkpoint\n')
  assert.equal(existsSync(join(repo, 'shared/only-ignored/post.txt')), false)
  assert.equal(readFileSync(join(repo, 'shared/only-ignored/debug.log'), 'utf8'), 'ignored-log\n')
  assert.equal(readFileSync(join(repo, 'dist/nested/bundle.js'), 'utf8'), 'ignored-bundle\n')
  assert.equal(existsSync(repo), true)
})

function withGitInvocationLog<T>(
  fn: (readInvocations: () => string[][]) => Promise<T>,
): Promise<T> {
  const realGit = execFileSync('which', ['git'], { encoding: 'utf8' }).trim()
  const shimDir = tempDir('sa-git-shim-')
  const logFile = join(shimDir, 'git-invocations.tsv')
  const shimPath = join(shimDir, 'git')
  const script = `#!/bin/sh
{
  first=1
  for arg in "$@"; do
    if [ "$first" -eq 1 ]; then
      printf '%s' "$arg"
      first=0
    else
      printf '\\t%s' "$arg"
    fi
  done
  printf '\\n'
} >> "${logFile}"
exec "${realGit}" "$@"
`
  writeFileSync(shimPath, script)
  chmodSync(shimPath, 0o755)
  const origPath = process.env.PATH ?? ''
  process.env.PATH = `${shimDir}${delimiter}${origPath}`
  const readInvocations = (): string[][] => {
    if (!existsSync(logFile)) return []
    return readFileSync(logFile, 'utf8')
      .split('\n')
      .filter(Boolean)
      .map((line) => line.split('\t'))
  }
  return fn(readInvocations).finally(() => {
    process.env.PATH = origPath
  })
}

test('isValidCheckpointRef accepts valid checkpoint refs and rejects control chars and invalid git ref tokens', () => {
  assert.equal(isValidCheckpointRef(`${CHECKPOINT_REF_PREFIX}T-1/cp_123_abcd1234`), true)
  assert.equal(isValidCheckpointRef(`${CHECKPOINT_REF_PREFIX}ticket.1_a/cp-2`), true)

  const invalidRefs = [
    '',
    'refs/heads/master',
    CHECKPOINT_REF_PREFIX,
    `${CHECKPOINT_REF_PREFIX}T-1/cp\0delete`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp\nline`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp\rline`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp\x1fctrl`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp\x7fdel`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp@{0}`,
    `${CHECKPOINT_REF_PREFIX}T-1//cp_1`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp_1/`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp_1.lock`,
    `${CHECKPOINT_REF_PREFIX}T-1.lock/cp_1`,
    `${CHECKPOINT_REF_PREFIX}../heads/master`,
    `${CHECKPOINT_REF_PREFIX}bad ref`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp~1`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp^1`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp:1`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp?1`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp*1`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp[1`,
    `${CHECKPOINT_REF_PREFIX}T-1/cp\\1`,
  ]
  for (const ref of invalidRefs) {
    assert.equal(
      isValidCheckpointRef(ref),
      false,
      `expected invalid ref to be rejected: ${JSON.stringify(ref)}`,
    )
  }
})

test('runWithConcurrency stops scheduling new work on first error and drains all in-flight workers before rejecting', async () => {
  const items = Array.from({ length: 20 }, (_, i) => i)
  const started: number[] = []
  let inFlight = 0
  let releaseInFlight!: () => void
  const gate = new Promise<void>((resolve) => {
    releaseInFlight = resolve
  })
  let allInitialStarted!: () => void
  const initialReady = new Promise<void>((resolve) => {
    allInitialStarted = resolve
  })

  let settled = false
  const runPromise = runWithConcurrency(items, 4, async (item) => {
    started.push(item)
    inFlight++
    if (started.length === 4) allInitialStarted()
    try {
      if (item === 1) {
        await initialReady
        throw new Error('boom-1')
      }
      await gate
    } finally {
      inFlight--
    }
  }).then(
    () => {
      settled = true
      return { ok: true as const }
    },
    (err: unknown) => {
      settled = true
      return { ok: false as const, err }
    },
  )

  await initialReady
  // Allow item 1 to throw and trigger the failure flag while items 0, 2, 3 remain in flight.
  await new Promise((r) => setTimeout(r, 20))
  assert.equal(
    settled,
    false,
    'runWithConcurrency must wait for in-flight workers before rejecting',
  )
  assert.equal(inFlight, 3)

  releaseInFlight()
  const result = await runPromise
  assert.equal(result.ok, false)
  assert.match((result.err as Error).message, /boom-1/)
  assert.equal(inFlight, 0, 'all in-flight workers must be drained on return')
  assert.deepEqual(
    started.slice().sort((a, b) => a - b),
    [0, 1, 2, 3],
    'no additional items should be started after the first worker fails',
  )
})

test('rewindGitCheckpoint treats rmdir EACCES during empty-dir pruning as non-fatal and still restores tracked files', async () => {
  const repo = initRepo('sa-cp-prune-eacces-')
  const cp = await captureGitCheckpoint({
    dir: repo,
    ticketId: 'T-eacces',
    kind: 'turn',
  })
  assert.ok(cp)

  // Mutate a tracked file and add a post-checkpoint file inside a directory whose parent will be read-only.
  writeFileSync(join(repo, 'tracked.txt'), 'broken\n')
  const roParent = join(repo, 'ro-parent')
  const childDir = join(roParent, 'empty-child')
  mkdirSync(childDir, { recursive: true })
  writeFileSync(join(childDir, 'post.txt'), 'extra\n')

  if (process.getuid && process.getuid() !== 0) {
    chmodSync(roParent, 0o555)
  }
  try {
    const res = await rewindGitCheckpoint({ workspaceDir: repo, ref: cp.ref })
    assert.deepEqual(res, { ok: true })
    assert.equal(readFileSync(join(repo, 'tracked.txt'), 'utf8'), 'v1\n')
    assert.equal(existsSync(join(childDir, 'post.txt')), false)
  } finally {
    if (process.getuid && process.getuid() !== 0) {
      chmodSync(roParent, 0o755)
    }
  }
})

test('deleteGitCheckpointRefs uses a single --no-deref --stdin -z batch on happy path and preserves symref targets', async () => {
  const repo = initRepo('sa-cp-batch-del-')
  const headSha = git(repo, 'rev-parse', 'HEAD')
  git(repo, 'branch', 'keep-branch', headSha)
  const validRefs: string[] = []
  const updateLines: string[] = []
  for (let i = 0; i < 10; i++) {
    const ref = `${CHECKPOINT_REF_PREFIX}T-batch/cp_${i}`
    validRefs.push(ref)
    updateLines.push(`update ${ref} ${headSha}`)
  }
  const keepRef = `${CHECKPOINT_REF_PREFIX}T-other/cp_keep`
  updateLines.push(`update ${keepRef} ${headSha}`)
  execFileSync('git', ['-C', repo, 'update-ref', '--stdin'], {
    input: `${updateLines.join('\n')}\n`,
    encoding: 'utf8',
  })

  // Create a checkpoint symbolic ref pointing to keep-branch; --no-deref must delete only the symref.
  const symRef = `${CHECKPOINT_REF_PREFIX}T-batch/cp_sym`
  git(repo, 'symbolic-ref', symRef, 'refs/heads/keep-branch')

  await withGitInvocationLog(async (readInvocations) => {
    await deleteGitCheckpointRefs({
      workspaceDir: repo,
      refs: [
        ...validRefs.slice(0, 5),
        validRefs[0],
        validRefs[2],
        symRef,
        `${CHECKPOINT_REF_PREFIX}T-batch/already_deleted_1`,
        'refs/heads/master',
        `${CHECKPOINT_REF_PREFIX}../heads/master`,
        `${CHECKPOINT_REF_PREFIX}T-batch/cp\0evil`,
        `${CHECKPOINT_REF_PREFIX}bad ref`,
        CHECKPOINT_REF_PREFIX,
        ...validRefs.slice(5),
        `${CHECKPOINT_REF_PREFIX}T-batch/already_deleted_2`,
      ],
    })

    const expectedSafeGitConfigArgs = [
      '-c',
      'core.fsmonitor=false',
      '-c',
      'core.hooksPath=/dev/null',
      '-c',
      'protocol.ext.allow=never',
    ]
    const updateRefCalls = readInvocations().filter((args) => args.includes('update-ref'))
    assert.equal(
      updateRefCalls.length,
      1,
      `expected 1 batched update-ref call, got ${JSON.stringify(updateRefCalls)}`,
    )
    assert.deepEqual(updateRefCalls[0].slice(2), [
      ...expectedSafeGitConfigArgs,
      'update-ref',
      '--no-deref',
      '--stdin',
      '-z',
    ])
  })

  const remaining = git(repo, 'for-each-ref', '--format=%(refname)', CHECKPOINT_REF_PREFIX)
    .split('\n')
    .filter(Boolean)
  assert.deepEqual(remaining, [keepRef])
  assert.equal(git(repo, 'rev-parse', 'HEAD'), headSha)
  assert.equal(git(repo, 'rev-parse', '--verify', 'refs/heads/keep-branch'), headSha)

  // Only invalid refs should also be a safe no-op.
  await deleteGitCheckpointRefs({
    workspaceDir: repo,
    refs: ['refs/heads/master', 'invalid', `${CHECKPOINT_REF_PREFIX}T-batch/cp.lock`],
  })
  assert.equal(git(repo, 'rev-parse', 'HEAD'), headSha)
})

test('deleteGitCheckpointRefs falls back to sequential --no-deref -d calls when batch transaction fails and preserves symref targets', async () => {
  const repo = initRepo('sa-cp-fallback-del-')
  const headSha = git(repo, 'rev-parse', 'HEAD')
  git(repo, 'branch', 'keep-fallback-branch', headSha)

  const ref1 = `${CHECKPOINT_REF_PREFIX}T-fb/cp_1`
  const refLocked = `${CHECKPOINT_REF_PREFIX}T-fb/cp_locked`
  const symRef = `${CHECKPOINT_REF_PREFIX}T-fb/cp_sym`
  git(repo, 'update-ref', ref1, headSha)
  git(repo, 'update-ref', refLocked, headSha)
  git(repo, 'symbolic-ref', symRef, 'refs/heads/keep-fallback-branch')

  // Create a .lock file on refLocked so the atomic --stdin -z batch fails, forcing sequential fallback.
  const lockFile = join(repo, '.git', `${refLocked}.lock`)
  writeFileSync(lockFile, '')
  try {
    await withGitInvocationLog(async (readInvocations) => {
      await deleteGitCheckpointRefs({
        workspaceDir: repo,
        refs: [ref1, refLocked, symRef],
      })

      const expectedSafeGitConfigArgs = [
        '-c',
        'core.fsmonitor=false',
        '-c',
        'core.hooksPath=/dev/null',
        '-c',
        'protocol.ext.allow=never',
      ]
      const updateRefCalls = readInvocations()
        .filter((args) => args.includes('update-ref'))
        .map((args) => args.slice(2))
      assert.deepEqual(updateRefCalls[0], [
        ...expectedSafeGitConfigArgs,
        'update-ref',
        '--no-deref',
        '--stdin',
        '-z',
      ])
      assert.deepEqual(updateRefCalls.slice(1), [
        [...expectedSafeGitConfigArgs, 'update-ref', '--no-deref', '-d', ref1],
        [...expectedSafeGitConfigArgs, 'update-ref', '--no-deref', '-d', refLocked],
        [...expectedSafeGitConfigArgs, 'update-ref', '--no-deref', '-d', symRef],
      ])
    })

    // Unlocked ref and symref were deleted; locked ref and target branch remain intact.
    assert.throws(() => git(repo, 'rev-parse', '--verify', ref1))
    assert.throws(() => git(repo, 'symbolic-ref', symRef))
    assert.equal(git(repo, 'rev-parse', '--verify', refLocked), headSha)
    assert.equal(git(repo, 'rev-parse', '--verify', 'refs/heads/keep-fallback-branch'), headSha)
  } finally {
    rmSync(lockFile, { force: true })
  }
})

test('rewindGitCheckpoint keeps the event loop responsive during a 1,000-file rewind', async () => {
  const repo = initRepo('sa-cp-evloop-')
  const cp = await captureGitCheckpoint({
    dir: repo,
    ticketId: 'T-evloop',
    kind: 'turn',
  })
  assert.ok(cp)

  const dirCount = 50
  const fileCount = 1000
  for (let d = 0; d < dirCount; d++) {
    mkdirSync(join(repo, 'gen', `g-${d % 10}`, `d-${d}`), { recursive: true })
  }
  for (let i = 0; i < fileCount; i++) {
    const d = i % dirCount
    writeFileSync(join(repo, 'gen', `g-${d % 10}`, `d-${d}`, `file-${i}.txt`), `data-${i}\n`)
  }

  const histogram = monitorEventLoopDelay({ resolution: 1 })
  let timerTicks = 0
  const timer = setInterval(() => {
    timerTicks++
  }, 5)
  histogram.enable()
  try {
    const res = await rewindGitCheckpoint({ workspaceDir: repo, ref: cp.ref })
    assert.deepEqual(res, { ok: true })
  } finally {
    histogram.disable()
    clearInterval(timer)
  }

  assert.equal(existsSync(join(repo, 'gen')), false)
  const p99Ms = histogram.percentile(99) / 1e6
  const maxMs = histogram.max / 1e6
  assert.ok(p99Ms < 100, `expected event-loop p99 delay < 100ms, got ${p99Ms.toFixed(2)}ms`)
  assert.ok(maxMs < 250, `expected max event-loop delay < 250ms, got ${maxMs.toFixed(2)}ms`)
  assert.ok(timerTicks > 0, `expected timer callbacks to fire during rewind, got ${timerTicks}`)
})
