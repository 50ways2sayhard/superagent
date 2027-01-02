import { mock, test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs'
import fsPromises from 'node:fs/promises'
import { join } from 'node:path'
import { monitorEventLoopDelay } from 'node:perf_hooks'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  bareMirrorDirFor,
  cleanupTicketWorktree,
  copyWorktreeIncludes,
  prepareGitWorkspace,
  prepareLocalWorkspace,
  withRepoLock,
  worktreeBranchName,
  worktreeDirFor,
} from '../../src/adapters/runner/worktree.ts'
import { openHub } from '../../src/hub/hub.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { ActivityItem, Outcome, ProjectWorkspace } from '../../src/protocol/assignment.ts'
import { defaultClientSources, ScriptedAgent, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

function git(cwd: string, ...args: string[]): string {
  return execFileSync('git', ['-C', cwd, ...args], {
    encoding: 'utf8',
    env: { ...process.env, GIT_TERMINAL_PROMPT: '0' },
  }).trim()
}

function initGitRepo(dir: string, files: Record<string, string> = { 'README.md': 'initial\n' }) {
  mkdirSync(dir, { recursive: true })
  git(dir, 'init')
  git(dir, 'config', 'user.email', 'test@example.com')
  git(dir, 'config', 'user.name', 'Test User')
  for (const [rel, content] of Object.entries(files)) {
    const abs = join(dir, rel)
    mkdirSync(join(abs, '..'), { recursive: true })
    writeFileSync(abs, content, 'utf8')
  }
  git(dir, 'add', '.')
  git(dir, 'commit', '-m', 'initial commit')
}

test('two concurrent tickets on the same local git project get distinct worktrees and branches without touching the live checkout', async () => {
  const root = tempDir('sa-wt-concurrent-')
  const repoDir = join(root, 'my-repo')
  const workRoot = join(root, 'work')
  initGitRepo(repoDir, { 'app.txt': 'v1\n' })
  const liveHeadBefore = git(repoDir, 'rev-parse', 'HEAD')
  const liveBranchBefore = git(repoDir, 'rev-parse', '--abbrev-ref', 'HEAD')

  const startedDirs = new Map<string, string>()
  const agent = new ScriptedAgent((ctx) => {
    startedDirs.set(ctx.shortName, ctx.dir)
    writeFileSync(join(ctx.dir, `${ctx.shortName}.txt`), `from ${ctx.shortName}\n`, 'utf8')
    return [{ type: 'report', status: 'ready', summary: `Done ${ctx.shortName}` }]
  })

  const runner = new Runner({ agent, workRoot })
  const outcomes: { id: string; outcome: Outcome }[] = []
  runner.attach({
    started() {},
    accepted() {},
    report() {},
    ended(id, outcome) {
      outcomes.push({ id, outcome })
    },
  })

  const workspace: ProjectWorkspace = {
    kind: 'local',
    name: 'my-repo',
    path: repoDir,
    isolation: 'worktree',
  }

  // Launch both concurrently.
  runner.launch({
    assignmentId: 'A-1',
    ticketId: 'T-1',
    shortName: 'ticket-one',
    prompt: 'Work on ticket one',
    context: [],
    workspace,
  })
  runner.launch({
    assignmentId: 'A-2',
    ticketId: 'T-2',
    shortName: 'ticket-two',
    prompt: 'Work on ticket two',
    context: [],
    workspace,
  })
  await runner.idle()

  assert.equal(outcomes.length, 2)
  assert.ok(outcomes.every((o) => o.outcome.reason === 'turn_end'))

  const dir1 = startedDirs.get('ticket-one')!
  const dir2 = startedDirs.get('ticket-two')!
  assert.equal(dir1, worktreeDirFor(workRoot, 'my-repo', 'ticket-one'))
  assert.equal(dir2, worktreeDirFor(workRoot, 'my-repo', 'ticket-two'))
  assert.notEqual(dir1, dir2)
  assert.notEqual(dir1, repoDir)
  assert.notEqual(dir2, repoDir)

  assert.equal(git(dir1, 'rev-parse', '--abbrev-ref', 'HEAD'), worktreeBranchName('ticket-one'))
  assert.equal(git(dir2, 'rev-parse', '--abbrev-ref', 'HEAD'), worktreeBranchName('ticket-two'))
  assert.equal(readFileSync(join(dir1, 'ticket-one.txt'), 'utf8'), 'from ticket-one\n')
  assert.equal(existsSync(join(dir1, 'ticket-two.txt')), false)
  assert.equal(readFileSync(join(dir2, 'ticket-two.txt'), 'utf8'), 'from ticket-two\n')
  assert.equal(existsSync(join(dir2, 'ticket-one.txt')), false)

  // Live checkout stays completely clean and untouched.
  assert.equal(git(repoDir, 'rev-parse', 'HEAD'), liveHeadBefore)
  assert.equal(git(repoDir, 'rev-parse', '--abbrev-ref', 'HEAD'), liveBranchBefore)
  assert.equal(git(repoDir, 'status', '--porcelain'), '')
  assert.equal(existsSync(join(repoDir, 'ticket-one.txt')), false)
  assert.equal(existsSync(join(repoDir, 'ticket-two.txt')), false)

  await runner.close()
})

test('follow-up turns reuse the exact same worktree directory across claude_code, codex, and pi profiles', async () => {
  const root = tempDir('sa-wt-resume-')
  const repoDir = join(root, 'repo')
  const workRoot = join(root, 'work')
  initGitRepo(repoDir)

  for (const agentKind of ['claude_code', 'codex', 'pi'] as const) {
    const agent = new ScriptedAgent((ctx) => {
      if (!ctx.resumeRef) {
        writeFileSync(join(ctx.dir, 'turn1.txt'), 'first turn edit\n', 'utf8')
      }
      return [{ type: 'report', status: 'ready', summary: `${agentKind} ok` }]
    })
    agent.kind = agentKind

    const runner = new Runner({ agent, workRoot })
    const outcomes: Outcome[] = []
    runner.attach({
      started() {},
      accepted() {},
      report() {},
      ended(_id, outcome) {
        outcomes.push(outcome)
      },
    })

    const shortName = `resume-${agentKind}`
    const workspace: ProjectWorkspace = { kind: 'local', name: 'repo', path: repoDir }
    runner.launch({
      assignmentId: `A-${agentKind}-1`,
      ticketId: `T-${agentKind}`,
      shortName,
      prompt: 'First turn',
      context: [],
      workspace,
    })
    await runner.idle()

    runner.launch({
      assignmentId: `A-${agentKind}-2`,
      ticketId: `T-${agentKind}`,
      shortName,
      prompt: 'Follow-up turn',
      context: [],
      resumeRef: `sess-${agentKind}`,
      workspace,
    })
    await runner.idle()

    assert.equal(outcomes.length, 2)
    assert.equal(outcomes[0].reason, 'turn_end')
    assert.equal(outcomes[1].reason, 'turn_end')
    assert.equal(agent.starts.length, 2)
    assert.equal(agent.starts[0].dir, agent.starts[1].dir)
    assert.equal(agent.starts[1].resumeRef, `sess-${agentKind}`)
    assert.equal(readFileSync(join(agent.starts[1].dir, 'turn1.txt'), 'utf8'), 'first turn edit\n')
    await runner.close()
  }
})

test('non-git local directories fall back to direct execution and explicit direct isolation runs in live directory', async () => {
  const root = tempDir('sa-wt-direct-')
  const plainDir = join(root, 'plain-folder')
  const gitDir = join(root, 'git-folder')
  const workRoot = join(root, 'work')
  mkdirSync(plainDir, { recursive: true })
  writeFileSync(join(plainDir, 'notes.txt'), 'hello\n', 'utf8')
  initGitRepo(gitDir)

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({ agent, workRoot })
  const outcomes: Outcome[] = []
  runner.attach({
    started() {},
    accepted() {},
    report() {},
    ended(_id, outcome) {
      outcomes.push(outcome)
    },
  })

  // Non-git directory with worktree isolation requested falls back to direct cleanly.
  runner.launch({
    assignmentId: 'A-plain',
    ticketId: 'T-plain',
    shortName: 't-plain',
    prompt: 'Check plain dir',
    context: [],
    workspace: { kind: 'local', name: 'plain', path: plainDir, isolation: 'worktree' },
  })
  // Git directory with explicit direct isolation runs in live checkout.
  runner.launch({
    assignmentId: 'A-direct',
    ticketId: 'T-direct',
    shortName: 't-direct',
    prompt: 'Check direct git dir',
    context: [],
    workspace: { kind: 'local', name: 'git-direct', path: gitDir, isolation: 'direct' },
  })
  await runner.idle()

  assert.equal(outcomes.length, 2)
  assert.ok(outcomes.every((o) => o.reason === 'turn_end'))
  assert.equal(agent.starts.find((s) => s.shortName === 't-plain')?.dir, plainDir)
  assert.equal(agent.starts.find((s) => s.shortName === 't-direct')?.dir, gitDir)
  assert.equal(existsSync(join(workRoot, 'worktrees')), false)
  await runner.close()
})

test('.worktreeinclude copies matched files, workspace.prepare runs in new worktree, and dirty checkouts warn without being modified', async () => {
  const root = tempDir('sa-wt-include-')
  const repoDir = join(root, 'app')
  const workRoot = join(root, 'work')
  initGitRepo(repoDir, {
    '.gitignore': '.env\n.env.*\nsecrets/\nignored.tmp\n',
    '.worktreeinclude': '# local dev secrets\n.env\n.env.local\nsecrets/\n!secrets/skip.txt\n',
    'README.md': 'hello\n',
  })
  // Create gitignored files matching .worktreeinclude and one excluded file.
  writeFileSync(join(repoDir, '.env'), 'API_KEY=123\n', 'utf8')
  writeFileSync(join(repoDir, '.env.local'), 'LOCAL=true\n', 'utf8')
  writeFileSync(join(repoDir, 'ignored.tmp'), 'should-not-copy\n', 'utf8')
  mkdirSync(join(repoDir, 'secrets'), { recursive: true })
  writeFileSync(join(repoDir, 'secrets', 'token.json'), '{"ok":true}\n', 'utf8')
  writeFileSync(join(repoDir, 'secrets', 'skip.txt'), 'nope\n', 'utf8')
  // Dirty uncommitted edit on tracked file in live checkout.
  writeFileSync(join(repoDir, 'README.md'), 'dirty local edit\n', 'utf8')

  const agent = new ScriptedAgent((ctx) => {
    // Assert copied files and prepare output exist before agent runs.
    assert.equal(readFileSync(join(ctx.dir, '.env'), 'utf8'), 'API_KEY=123\n')
    assert.equal(readFileSync(join(ctx.dir, '.env.local'), 'utf8'), 'LOCAL=true\n')
    assert.equal(readFileSync(join(ctx.dir, 'secrets', 'token.json'), 'utf8'), '{"ok":true}\n')
    assert.equal(existsSync(join(ctx.dir, 'secrets', 'skip.txt')), false)
    assert.equal(existsSync(join(ctx.dir, 'ignored.tmp')), false)
    assert.equal(readFileSync(join(ctx.dir, 'prepared.marker'), 'utf8').trim(), 'ran-prepare')
    // Worktree branched from HEAD, not dirty working tree.
    assert.equal(readFileSync(join(ctx.dir, 'README.md'), 'utf8'), 'hello\n')
    return [{ type: 'report', status: 'ready', summary: 'verified' }]
  })

  const activities: ActivityItem[] = []
  const outcomes: Outcome[] = []
  const runner = new Runner({
    agent,
    workRoot,
    prepare: 'echo ran-prepare > "$SA_DIR/prepared.marker"',
  })
  runner.attach({
    started() {},
    accepted() {},
    report() {},
    activity(_id, item) {
      activities.push(item)
    },
    ended(_id, outcome) {
      outcomes.push(outcome)
    },
  })

  runner.launch({
    assignmentId: 'A-inc-1',
    ticketId: 'T-inc-1',
    shortName: 't-inc-1',
    prompt: 'Verify include',
    context: [],
    workspace: { kind: 'local', name: 'app', path: repoDir, isolation: 'worktree' },
  })
  await runner.idle()

  assert.equal(outcomes[0]?.reason, 'turn_end')
  assert.ok(
    activities.some((a) => /uncommitted changes/i.test(a.text)),
    `expected dirty checkout warning, got: ${JSON.stringify(activities)}`,
  )
  // Live checkout's uncommitted edit was preserved intact.
  assert.equal(readFileSync(join(repoDir, 'README.md'), 'utf8'), 'dirty local edit\n')

  await runner.close()
})

test('remote git project clones bare mirror once under workRoot/repos/ and creates subsequent ticket worktrees via fetch + worktree add', async () => {
  const root = tempDir('sa-wt-remote-')
  const bareRemote = join(root, 'remote.git')
  const seedDir = join(root, 'seed')
  const workRoot = join(root, 'work')

  execFileSync('git', ['init', '--bare', bareRemote], { stdio: 'ignore' })
  execFileSync('git', ['clone', bareRemote, seedDir], { stdio: 'ignore' })
  git(seedDir, 'config', 'user.email', 'test@example.com')
  git(seedDir, 'config', 'user.name', 'Test User')
  git(seedDir, 'checkout', '-b', 'main')
  writeFileSync(join(seedDir, 'README.md'), 'v1\n', 'utf8')
  git(seedDir, 'add', 'README.md')
  git(seedDir, 'commit', '-m', 'v1')
  git(seedDir, 'push', '-u', 'origin', 'main')

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({ agent, workRoot })
  const outcomes: Outcome[] = []
  runner.attach({
    started() {},
    accepted() {},
    report() {},
    ended(_id, outcome) {
      outcomes.push(outcome)
    },
  })

  const gitUrl = `file://${bareRemote}`
  const workspace: ProjectWorkspace = { kind: 'git', name: 'remote-app', gitUrl, branch: 'main' }

  // First ticket creates the bare mirror and first worktree.
  runner.launch({
    assignmentId: 'A-r1',
    ticketId: 'T-r1',
    shortName: 'remote-t1',
    prompt: 'First remote ticket',
    context: [],
    workspace,
  })
  await runner.idle()

  const mirrorDir = bareMirrorDirFor(workRoot, gitUrl)
  assert.ok(existsSync(join(mirrorDir, 'HEAD')), 'bare mirror should exist under workRoot/repos/')
  assert.equal(readdirSync(join(workRoot, 'repos')).length, 1)
  assert.equal(agent.starts[0].dir, worktreeDirFor(workRoot, 'remote-app', 'remote-t1'))
  assert.equal(readFileSync(join(agent.starts[0].dir, 'README.md'), 'utf8'), 'v1\n')

  // Push a new commit to the remote; second ticket must fetch into the same bare mirror and see v2.
  writeFileSync(join(seedDir, 'README.md'), 'v2\n', 'utf8')
  git(seedDir, 'add', 'README.md')
  git(seedDir, 'commit', '-m', 'v2')
  git(seedDir, 'push', 'origin', 'main')

  runner.launch({
    assignmentId: 'A-r2',
    ticketId: 'T-r2',
    shortName: 'remote-t2',
    prompt: 'Second remote ticket',
    context: [],
    workspace,
  })
  await runner.idle()

  assert.equal(outcomes.length, 2)
  assert.ok(outcomes.every((o) => o.reason === 'turn_end'))
  assert.equal(readdirSync(join(workRoot, 'repos')).length, 1, 'must reuse single bare mirror')
  assert.equal(agent.starts[1].dir, worktreeDirFor(workRoot, 'remote-app', 'remote-t2'))
  assert.equal(readFileSync(join(agent.starts[1].dir, 'README.md'), 'utf8'), 'v2\n')
  assert.equal(
    git(agent.starts[1].dir, 'rev-parse', '--abbrev-ref', 'HEAD'),
    worktreeBranchName('remote-t2'),
  )
  // First ticket's worktree still has v1 untouched.
  assert.equal(readFileSync(join(agent.starts[0].dir, 'README.md'), 'utf8'), 'v1\n')

  await runner.close()
})

test('archiving a completed ticket removes its managed worktree and prunes metadata while preserving unmerged branches', async () => {
  const root = tempDir('sa-wt-archive-')
  const repoDir = join(root, 'proj')
  const workRoot = join(root, 'work')
  initGitRepo(repoDir, { 'README.md': 'base\n' })

  const agent = new ScriptedAgent((ctx) => {
    // Make an unmerged commit on the ticket's worktree branch.
    writeFileSync(join(ctx.dir, 'feature.txt'), 'unmerged feature\n', 'utf8')
    git(ctx.dir, 'add', 'feature.txt')
    git(ctx.dir, 'commit', '-m', 'add unmerged feature')
    return [{ type: 'report', status: 'ready', summary: 'Feature committed' }]
  })

  const runner = new Runner({ agent, workRoot })
  const mainSession = {
    bind() {},
    async route(candidates: { triggerId: string }[]) {
      return candidates.map((c) => ({ triggerId: c.triggerId, decision: 'accept' as const }))
    },
  }
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath: tempDbPath(),
    allowlist: ['alice'],
    sources: [],
    mainSession,
    executor: runner,
    projects: [{ name: 'proj', kind: 'local', path: repoDir, isolation: 'worktree' }],
  })

  try {
    const ev: GuiEvent = {
      source: 'gui',
      kind: 'instruct',
      requestId: 'req-wt-1',
      login: 'alice',
      text: '@proj build feature',
    }
    hub.receive(ev)
    await hub.drain()
    const tickets = hub.tickets()
    assert.equal(tickets.length, 1)
    const ticketId = tickets[0].id

    assert.equal(agent.starts.length, 1)
    const wtDir = agent.starts[0].dir
    assert.ok(wtDir.startsWith(join(workRoot, 'worktrees', 'proj')))
    assert.equal(existsSync(wtDir), true)
    const branch = git(wtDir, 'rev-parse', '--abbrev-ref', 'HEAD')
    assert.match(branch, /^superagent\//)

    // Archive the completed ticket via Hub.
    const archived = hub.archiveTicket(ticketId, { login: 'alice', admin: true }, 'done')
    assert.equal(archived, 'archived')
    await runner.idle()

    // Worktree directory is removed and pruned from `git worktree list`.
    assert.equal(existsSync(wtDir), false)
    const worktreeList = git(repoDir, 'worktree', 'list', '--porcelain')
    assert.doesNotMatch(worktreeList, new RegExp(wtDir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')))

    // Unmerged branch is preserved in the repository.
    const branchRef = git(repoDir, 'show-ref', '--verify', `refs/heads/${branch}`)
    assert.ok(branchRef.length > 0, 'unmerged branch must be preserved after archive cleanup')

    // Live checkout remains clean on its original commit.
    assert.equal(existsSync(join(repoDir, 'feature.txt')), false)
    assert.equal(git(repoDir, 'status', '--porcelain'), '')
  } finally {
    await hub.close()
  }
})

test('same-worktree callers wait for .worktreeinclude copies while distinct tickets overlap include copying outside withRepoLock', async () => {
  const root = tempDir('sa-wt-locks-')
  const repoDir = join(root, 'repo')
  const workRoot = join(root, 'work')
  initGitRepo(repoDir, {
    '.gitignore': 'ignored/\n',
    '.worktreeinclude': 'ignored/**\n',
    'README.md': 'base\n',
  })

  const payload = 'x'.repeat(256)
  const totalDirs = 4
  const filesPerDir = 10
  for (let d = 0; d < totalDirs; d++) {
    const dir = join(repoDir, 'ignored', `d${d}`)
    mkdirSync(dir, { recursive: true })
    for (let f = 0; f < filesPerDir; f++) {
      writeFileSync(join(dir, `f${f}.txt`), payload, 'utf8')
    }
  }

  const workspace: Extract<ProjectWorkspace, { kind: 'local' }> = {
    kind: 'local',
    name: 'repo',
    path: repoDir,
    isolation: 'worktree',
  }

  const verifyAllIncludesCopied = (dir: string) => {
    for (let d = 0; d < totalDirs; d++) {
      for (let f = 0; f < filesPerDir; f++) {
        assert.equal(
          existsSync(join(dir, 'ignored', `d${d}`, `f${f}.txt`)),
          true,
          `expected ignored/d${d}/f${f}.txt to exist immediately upon prepareLocalWorkspace resolution`,
        )
      }
    }
  }

  const deferred = () => {
    let resolve!: () => void
    const promise = new Promise<void>((r) => {
      resolve = r
    })
    return { promise, resolve }
  }

  // 1. Two concurrent callers for the same worktree must both wait until include copying finishes
  //    and observe every copied .worktreeinclude file upon resolution.
  const sameCopyEntered = deferred()
  const allowSameCopyToFinish = deferred()
  let sameCopyFinished = false
  let sameASettledEarly = false
  let sameBSettledEarly = false

  const sameA = prepareLocalWorkspace({
    workRoot,
    shortName: 'same-ticket',
    workspace,
    copyIncludes: async (sourceRoot, worktreeDir) => {
      sameCopyEntered.resolve()
      await allowSameCopyToFinish.promise
      const copied = await copyWorktreeIncludes(sourceRoot, worktreeDir)
      sameCopyFinished = true
      return copied
    },
  }).then((res) => {
    if (!sameCopyFinished) sameASettledEarly = true
    verifyAllIncludesCopied(res.dir)
    return res
  })

  await sameCopyEntered.promise
  const sameB = prepareLocalWorkspace({
    workRoot,
    shortName: 'same-ticket',
    workspace,
  }).then((res) => {
    if (!sameCopyFinished) sameBSettledEarly = true
    verifyAllIncludesCopied(res.dir)
    return res
  })

  // Give sameB a chance to wrongly resolve while sameA's copy is still paused.
  await new Promise((r) => setTimeout(r, 25))
  assert.equal(sameASettledEarly, false, 'sameA must wait for copyIncludes to finish')
  assert.equal(sameBSettledEarly, false, 'sameB must wait for sameA copyIncludes to finish')
  allowSameCopyToFinish.resolve()

  const [resSameA, resSameB] = await Promise.all([sameA, sameB])
  assert.equal(resSameA.dir, resSameB.dir)
  assert.equal(resSameA.isolated, true)
  assert.equal(resSameB.isolated, true)
  assert.equal([resSameA.created, resSameB.created].filter(Boolean).length, 1)

  // 2. Two distinct tickets on the same repo must overlap include copying outside withRepoLock:
  //    hold overlap-a inside copyIncludes until overlap-b finishes creating its own worktree.
  //    If withRepoLock were still held during copyIncludes, overlap-b would block until timeout.
  const wtA = worktreeDirFor(workRoot, 'repo', 'overlap-a')
  const wtB = worktreeDirFor(workRoot, 'repo', 'overlap-b')
  const aEnteredCopy = deferred()
  const bFinishedWorktree = deferred()
  let aSettled = false
  let bEnteredCopyWhileAPaused = false

  const overlapA = prepareLocalWorkspace({
    workRoot,
    shortName: 'overlap-a',
    workspace,
    copyIncludes: async (sourceRoot, worktreeDir) => {
      aEnteredCopy.resolve()
      await bFinishedWorktree.promise
      return copyWorktreeIncludes(sourceRoot, worktreeDir)
    },
  }).finally(() => {
    aSettled = true
  })

  await aEnteredCopy.promise
  assert.equal(existsSync(join(wtA, '.git')), true, 'expected wtA/.git before copyIncludes runs')

  const overlapB = prepareLocalWorkspace({
    workRoot,
    shortName: 'overlap-b',
    workspace,
    copyIncludes: async (sourceRoot, worktreeDir) => {
      bEnteredCopyWhileAPaused = !aSettled && existsSync(join(wtA, '.git'))
      assert.equal(existsSync(join(wtB, '.git')), true)
      bFinishedWorktree.resolve()
      return copyWorktreeIncludes(sourceRoot, worktreeDir)
    },
  })

  let timeout: NodeJS.Timeout | undefined
  try {
    const [resA, resB] = await Promise.race([
      Promise.all([overlapA, overlapB]),
      new Promise<never>((_, reject) => {
        timeout = setTimeout(() => {
          bFinishedWorktree.resolve()
          reject(
            new Error('overlap-b was blocked behind overlap-a copyIncludes (withRepoLock held?)'),
          )
        }, 5000)
      }),
    ])
    verifyAllIncludesCopied(resA.dir)
    verifyAllIncludesCopied(resB.dir)
    assert.equal(
      bEnteredCopyWhileAPaused,
      true,
      'expected overlap-b to enter copyIncludes while overlap-a was still copying',
    )
  } finally {
    if (timeout) clearTimeout(timeout)
  }
})

test('5,000-file worktree prepare and fallback cleanup keep event-loop max delay under 25 ms', async () => {
  const root = tempDir('sa-wt-bench-')
  const repoDir = join(root, 'repo')
  const workRoot = join(root, 'work')
  initGitRepo(repoDir, {
    '.gitignore': 'ignored/\n',
    '.worktreeinclude':
      'ignored/dir-0/**\nignored/dir-1/**\nignored/dir-2/**\nignored/dir-3/**\nignored/dir-4/**\n',
    'README.md': 'bench\n',
  })

  // Generate 5,000 gitignored files across 50 directories (500 matched by .worktreeinclude).
  for (let d = 0; d < 50; d++) {
    const dir = join(repoDir, 'ignored', `dir-${d}`)
    mkdirSync(dir, { recursive: true })
    for (let f = 0; f < 100; f++) {
      writeFileSync(join(dir, `file-${f}.txt`), `payload-${d}-${f}\n`, 'utf8')
    }
  }

  const yieldLoop = () => new Promise((r) => setTimeout(r, 5))

  await yieldLoop()
  const prepHist = monitorEventLoopDelay({ resolution: 1 })
  prepHist.enable()
  let prepTicks = 0
  const prepTimer = setInterval(() => {
    prepTicks++
  }, 5)
  try {
    const prepared = await prepareLocalWorkspace({
      workRoot,
      shortName: 'bench-ticket',
      workspace: { kind: 'local', name: 'repo', path: repoDir, isolation: 'worktree' },
    })
    await yieldLoop()
    assert.equal(prepared.created, true)
    assert.equal(existsSync(join(prepared.dir, 'ignored', 'dir-0', 'file-0.txt')), true)
    assert.equal(existsSync(join(prepared.dir, 'ignored', 'dir-4', 'file-99.txt')), true)
    assert.equal(existsSync(join(prepared.dir, 'ignored', 'dir-5', 'file-0.txt')), false)
  } finally {
    clearInterval(prepTimer)
    prepHist.disable()
  }
  const prepMaxMs = prepHist.max / 1e6
  assert.ok(prepTicks > 0, 'expected timer ticks to fire during prepareLocalWorkspace')
  assert.ok(
    prepMaxMs < 25,
    `expected prepareLocalWorkspace max event-loop delay < 25 ms, got ${prepMaxMs.toFixed(2)} ms`,
  )

  // Populate worktree with 5,000 files and remove .git so cleanupTicketWorktree runs fallback recursive removal.
  const wtDir = worktreeDirFor(workRoot, 'repo', 'bench-ticket')
  rmSync(join(wtDir, '.git'), { force: true })
  for (let d = 0; d < 50; d++) {
    const dir = join(wtDir, 'extra', `dir-${d}`)
    mkdirSync(dir, { recursive: true })
    for (let f = 0; f < 100; f++) {
      writeFileSync(join(dir, `file-${f}.txt`), 'x', 'utf8')
    }
  }

  await yieldLoop()
  const cleanHist = monitorEventLoopDelay({ resolution: 1 })
  cleanHist.enable()
  let cleanTicks = 0
  const cleanTimer = setInterval(() => {
    cleanTicks++
  }, 5)
  try {
    await cleanupTicketWorktree({
      workRoot,
      shortName: 'bench-ticket',
      workspace: {
        kind: 'local',
        name: 'repo',
        path: join(root, 'missing-repo'),
        isolation: 'worktree',
      },
    })
    await yieldLoop()
  } finally {
    clearInterval(cleanTimer)
    cleanHist.disable()
  }
  const cleanMaxMs = cleanHist.max / 1e6
  assert.equal(existsSync(wtDir), false)
  assert.ok(cleanTicks > 0, 'expected timer ticks to fire during fallback cleanupTicketWorktree')
  assert.ok(
    cleanMaxMs < 25,
    `expected fallback cleanupTicketWorktree max event-loop delay < 25 ms, got ${cleanMaxMs.toFixed(2)} ms`,
  )
})

test('copyWorktreeIncludes prunes unrelated subtrees for anchored rules', async () => {
  const root = tempDir('sa-wt-prune-anchored-')
  const sourceDir = join(root, 'src-repo')
  const worktreeDir = join(root, 'wt')
  mkdirSync(sourceDir, { recursive: true })
  mkdirSync(worktreeDir, { recursive: true })

  writeFileSync(
    join(sourceDir, '.worktreeinclude'),
    '/.env\nconfig/*.local.json\nignored/dir-0/**\n',
    'utf8',
  )
  writeFileSync(join(sourceDir, '.env'), 'ROOT_ENV=1\n', 'utf8')
  mkdirSync(join(sourceDir, 'config', 'nested'), { recursive: true })
  writeFileSync(join(sourceDir, 'config', 'dev.local.json'), '{"dev":true}\n', 'utf8')
  writeFileSync(join(sourceDir, 'config', 'nested', 'deep.local.json'), '{"deep":true}\n', 'utf8')
  mkdirSync(join(sourceDir, 'ignored', 'dir-0', 'sub'), { recursive: true })
  writeFileSync(join(sourceDir, 'ignored', 'dir-0', 'sub', 'a.txt'), 'keep\n', 'utf8')
  mkdirSync(join(sourceDir, 'ignored', 'dir-1', 'deep'), { recursive: true })
  writeFileSync(join(sourceDir, 'ignored', 'dir-1', 'deep', 'b.txt'), 'skip\n', 'utf8')
  mkdirSync(join(sourceDir, 'unrelated', 'sub'), { recursive: true })
  writeFileSync(join(sourceDir, 'unrelated', 'sub', '.env'), 'SHOULD_NOT_COPY=1\n', 'utf8')

  const readDirs: string[] = []
  const origReaddir = fsPromises.readdir
  const spy = mock.method(fsPromises, 'readdir', (...args: Parameters<typeof origReaddir>) => {
    readDirs.push(String(args[0]))
    return origReaddir(...args)
  })
  try {
    const copied = await copyWorktreeIncludes(sourceDir, worktreeDir)
    assert.deepEqual([...copied].sort(), [
      '.env',
      'config/dev.local.json',
      'ignored/dir-0/sub/a.txt',
    ])
    assert.equal(existsSync(join(worktreeDir, 'config', 'nested', 'deep.local.json')), false)
    assert.equal(existsSync(join(worktreeDir, 'ignored', 'dir-1', 'deep', 'b.txt')), false)
    assert.equal(existsSync(join(worktreeDir, 'unrelated', 'sub', '.env')), false)

    assert.equal(
      readDirs.some((d) => d.includes('unrelated')),
      false,
      `expected unrelated/ to be pruned, got readdir calls: ${JSON.stringify(readDirs)}`,
    )
    assert.equal(
      readDirs.some((d) => d.includes('dir-1')),
      false,
      `expected ignored/dir-1/ to be pruned, got readdir calls: ${JSON.stringify(readDirs)}`,
    )
    assert.equal(
      readDirs.some((d) => d.includes(join('config', 'nested'))),
      false,
      `expected config/nested/ to be pruned, got readdir calls: ${JSON.stringify(readDirs)}`,
    )
  } finally {
    spy.mock.restore()
  }
})

test('copyWorktreeIncludes skips only node_modules by default, preserves build-named dirs, and supports wildcard opt-in', async () => {
  const root = tempDir('sa-wt-default-skips-')
  const sourceDir = join(root, 'src-repo')
  const worktreeDir = join(root, 'wt')
  mkdirSync(sourceDir, { recursive: true })
  mkdirSync(worktreeDir, { recursive: true })

  // 1. Unanchored/wildcard rules skip `node_modules` (even with comments or negations mentioning it),
  //    but do NOT silently drop matches inside directories named `build`, `out`, `dist`, `target`, etc.
  writeFileSync(
    join(sourceDir, '.worktreeinclude'),
    '# node_modules comment should not opt in\n.env\n*.local.json\n**/*.env\n!node_modules/\n',
    'utf8',
  )
  mkdirSync(join(sourceDir, 'packages', 'build'), { recursive: true })
  writeFileSync(join(sourceDir, 'packages', 'build', '.env'), 'BUILD_ENV=1\n', 'utf8')
  mkdirSync(join(sourceDir, 'tools', 'out'), { recursive: true })
  writeFileSync(join(sourceDir, 'tools', 'out', 'config.local.json'), '{"out":true}\n', 'utf8')
  mkdirSync(join(sourceDir, 'dist', 'nested'), { recursive: true })
  writeFileSync(join(sourceDir, 'dist', 'nested', '.env'), 'DIST_ENV=1\n', 'utf8')
  mkdirSync(join(sourceDir, 'node_modules', 'pkg'), { recursive: true })
  writeFileSync(join(sourceDir, 'node_modules', 'pkg', '.env'), 'SKIP=1\n', 'utf8')

  const readDirs1: string[] = []
  const origReaddir = fsPromises.readdir
  let spy = mock.method(fsPromises, 'readdir', (...args: Parameters<typeof origReaddir>) => {
    readDirs1.push(String(args[0]))
    return origReaddir(...args)
  })
  try {
    const copied = await copyWorktreeIncludes(sourceDir, worktreeDir)
    assert.deepEqual([...copied].sort(), [
      'dist/nested/.env',
      'packages/build/.env',
      'tools/out/config.local.json',
    ])
    assert.equal(
      readDirs1.some((d) => d.includes('node_modules')),
      false,
      `expected node_modules/ to be skipped, got readdir calls: ${JSON.stringify(readDirs1)}`,
    )
  } finally {
    spy.mock.restore()
  }

  // 2. Literal and wildcard positive rules targeting node_modules or build-named dirs opt them in
  //    while still pruning unrelated subdirectories.
  const worktreeDir2 = join(root, 'wt2')
  mkdirSync(worktreeDir2, { recursive: true })
  writeFileSync(
    join(sourceDir, '.worktreeinclude'),
    'd*st/manifest.json\nb?ild/local.cfg\nout*/config.json\nnode_*/.cache/config.json\n',
    'utf8',
  )
  writeFileSync(join(sourceDir, 'dist', 'manifest.json'), '{"ok":true}\n', 'utf8')
  mkdirSync(join(sourceDir, 'build'), { recursive: true })
  writeFileSync(join(sourceDir, 'build', 'local.cfg'), 'cfg=1\n', 'utf8')
  mkdirSync(join(sourceDir, 'out'), { recursive: true })
  writeFileSync(join(sourceDir, 'out', 'config.json'), '{"o":1}\n', 'utf8')
  mkdirSync(join(sourceDir, 'node_modules', '.cache'), { recursive: true })
  writeFileSync(
    join(sourceDir, 'node_modules', '.cache', 'config.json'),
    '{"cached":true}\n',
    'utf8',
  )
  mkdirSync(join(sourceDir, 'node_modules', 'lodash'), { recursive: true })
  writeFileSync(
    join(sourceDir, 'node_modules', 'lodash', 'index.js'),
    'module.exports = {}\n',
    'utf8',
  )

  const readDirs2: string[] = []
  spy = mock.method(fsPromises, 'readdir', (...args: Parameters<typeof origReaddir>) => {
    readDirs2.push(String(args[0]))
    return origReaddir(...args)
  })
  try {
    const copied2 = await copyWorktreeIncludes(sourceDir, worktreeDir2)
    assert.deepEqual([...copied2].sort(), [
      'build/local.cfg',
      'dist/manifest.json',
      'node_modules/.cache/config.json',
      'out/config.json',
    ])
    assert.equal(
      readDirs2.some((d) => d.includes('lodash')),
      false,
      `expected node_modules/lodash to be pruned, got readdir calls: ${JSON.stringify(readDirs2)}`,
    )
  } finally {
    spy.mock.restore()
  }
})

test('copyWorktreeIncludes prunes negated directories and respects later positive re-inclusion', async () => {
  const root = tempDir('sa-wt-negated-dir-')
  const sourceDir = join(root, 'src-repo')
  const worktreeDir = join(root, 'wt')
  mkdirSync(sourceDir, { recursive: true })
  mkdirSync(worktreeDir, { recursive: true })

  mkdirSync(join(sourceDir, 'secrets', 'active'), { recursive: true })
  mkdirSync(join(sourceDir, 'secrets', 'archive', 'old'), { recursive: true })
  writeFileSync(join(sourceDir, 'secrets', 'active', 'key.txt'), 'active\n', 'utf8')
  writeFileSync(join(sourceDir, 'secrets', 'archive', 'keep.txt'), 'keep\n', 'utf8')
  writeFileSync(join(sourceDir, 'secrets', 'archive', 'drop.txt'), 'drop\n', 'utf8')
  writeFileSync(join(sourceDir, 'secrets', 'archive', 'old', 'ancient.txt'), 'old\n', 'utf8')

  // 1. Negated directory without later re-inclusion is never read.
  writeFileSync(join(sourceDir, '.worktreeinclude'), 'secrets/\n!secrets/archive/\n', 'utf8')
  const readDirs1: string[] = []
  const origReaddir = fsPromises.readdir
  let spy = mock.method(fsPromises, 'readdir', (...args: Parameters<typeof origReaddir>) => {
    readDirs1.push(String(args[0]))
    return origReaddir(...args)
  })
  try {
    const copied1 = await copyWorktreeIncludes(sourceDir, worktreeDir)
    assert.deepEqual(copied1, ['secrets/active/key.txt'])
    assert.equal(
      readDirs1.some((d) => d.includes('archive')),
      false,
      `expected secrets/archive to be pruned, got readdir calls: ${JSON.stringify(readDirs1)}`,
    )
  } finally {
    spy.mock.restore()
  }

  // 2. Later positive rule re-includes secrets/archive/keep.txt while still pruning secrets/archive/old/.
  const worktreeDir2 = join(root, 'wt2')
  mkdirSync(worktreeDir2, { recursive: true })
  writeFileSync(
    join(sourceDir, '.worktreeinclude'),
    'secrets/\n!secrets/archive/\nsecrets/archive/keep.txt\n',
    'utf8',
  )
  const readDirs2: string[] = []
  spy = mock.method(fsPromises, 'readdir', (...args: Parameters<typeof origReaddir>) => {
    readDirs2.push(String(args[0]))
    return origReaddir(...args)
  })
  try {
    const copied2 = await copyWorktreeIncludes(sourceDir, worktreeDir2)
    assert.deepEqual([...copied2].sort(), ['secrets/active/key.txt', 'secrets/archive/keep.txt'])
    assert.equal(existsSync(join(worktreeDir2, 'secrets', 'archive', 'drop.txt')), false)
    assert.equal(
      readDirs2.some((d) => d.includes(join('archive', 'old'))),
      false,
      `expected secrets/archive/old to be pruned, got readdir calls: ${JSON.stringify(readDirs2)}`,
    )
  } finally {
    spy.mock.restore()
  }
})

test('copyWorktreeIncludes handles symlinked files and directories with pruning and root containment', async () => {
  const root = tempDir('sa-wt-symlinks-')
  const sourceDir = join(root, 'src-repo')
  const outsideDir = join(root, 'outside')
  const worktreeDir = join(root, 'wt')
  mkdirSync(sourceDir, { recursive: true })
  mkdirSync(outsideDir, { recursive: true })
  mkdirSync(worktreeDir, { recursive: true })

  writeFileSync(
    join(sourceDir, '.worktreeinclude'),
    'linked.env\nlinked-dir/\noutside.env\n',
    'utf8',
  )
  writeFileSync(join(sourceDir, 'real.env'), 'REAL=1\n', 'utf8')
  writeFileSync(join(sourceDir, 'ignored-real.txt'), 'NOPE=1\n', 'utf8')
  writeFileSync(join(outsideDir, 'secret.env'), 'OUTSIDE=1\n', 'utf8')
  mkdirSync(join(sourceDir, 'real-dir'), { recursive: true })
  writeFileSync(join(sourceDir, 'real-dir', 'item.txt'), 'ITEM=1\n', 'utf8')

  symlinkSync(join(sourceDir, 'real.env'), join(sourceDir, 'linked.env'))
  symlinkSync(join(sourceDir, 'ignored-real.txt'), join(sourceDir, 'ignored-link.txt'))
  symlinkSync(join(outsideDir, 'secret.env'), join(sourceDir, 'outside.env'))
  symlinkSync(join(sourceDir, 'real-dir'), join(sourceDir, 'linked-dir'))

  const copied = await copyWorktreeIncludes(sourceDir, worktreeDir)
  assert.deepEqual([...copied].sort(), ['linked-dir/item.txt', 'linked.env'])
  assert.equal(readFileSync(join(worktreeDir, 'linked.env'), 'utf8'), 'REAL=1\n')
  assert.equal(readFileSync(join(worktreeDir, 'linked-dir', 'item.txt'), 'utf8'), 'ITEM=1\n')
  assert.equal(existsSync(join(worktreeDir, 'outside.env')), false)
  assert.equal(existsSync(join(worktreeDir, 'ignored-link.txt')), false)
})

test('copyWorktreeIncludes keeps readdir count bounded when large artifact trees exist', async () => {
  const root = tempDir('sa-wt-bounded-readdir-')
  const sourceDir = join(root, 'src-repo')
  const worktreeDir = join(root, 'wt')
  mkdirSync(sourceDir, { recursive: true })
  mkdirSync(worktreeDir, { recursive: true })

  writeFileSync(join(sourceDir, '.env'), 'OK=1\n', 'utf8')
  mkdirSync(join(sourceDir, 'config'), { recursive: true })
  writeFileSync(join(sourceDir, 'config', 'app.local.json'), '{"ok":true}\n', 'utf8')

  for (const artifactRoot of ['target', 'dist', 'build', '.venv', 'node_modules']) {
    for (let d = 0; d < 25; d++) {
      const dir = join(sourceDir, artifactRoot, `chunk-${d}`)
      mkdirSync(dir, { recursive: true })
      for (let f = 0; f < 10; f++) {
        writeFileSync(join(dir, `artifact-${f}.bin`), 'x', 'utf8')
      }
    }
  }

  // 1. Anchored rules prune all unrelated artifact trees via prefix pruning.
  writeFileSync(join(sourceDir, '.worktreeinclude'), '/.env\nconfig/*.local.json\n', 'utf8')
  let readdirCount = 0
  const origReaddir = fsPromises.readdir
  let spy = mock.method(fsPromises, 'readdir', (...args: Parameters<typeof origReaddir>) => {
    readdirCount++
    return origReaddir(...args)
  })
  try {
    const copied = await copyWorktreeIncludes(sourceDir, worktreeDir)
    assert.deepEqual([...copied].sort(), ['.env', 'config/app.local.json'])
    assert.ok(
      readdirCount < 10,
      `expected bounded readdir calls (< 10) for anchored rules with large artifact trees, got ${readdirCount}`,
    )
  } finally {
    spy.mock.restore()
  }

  // 2. Unanchored rule with explicit negated artifact dirs + implicit node_modules skip stays bounded.
  const worktreeDir2 = join(root, 'wt2')
  mkdirSync(worktreeDir2, { recursive: true })
  writeFileSync(
    join(sourceDir, '.worktreeinclude'),
    '.env\nconfig/*.local.json\n!target/\n!dist/\n!build/\n!.venv/\n',
    'utf8',
  )
  readdirCount = 0
  spy = mock.method(fsPromises, 'readdir', (...args: Parameters<typeof origReaddir>) => {
    readdirCount++
    return origReaddir(...args)
  })
  try {
    const copied2 = await copyWorktreeIncludes(sourceDir, worktreeDir2)
    assert.deepEqual([...copied2].sort(), ['.env', 'config/app.local.json'])
    assert.ok(
      readdirCount < 10,
      `expected bounded readdir calls (< 10) for negated artifact trees, got ${readdirCount}`,
    )
  } finally {
    spy.mock.restore()
  }
})

function resolveRealGit(): string {
  return execFileSync('which', ['git'], { encoding: 'utf8' }).trim()
}

async function withGitShim<T>(
  binDir: string,
  scriptBody: string,
  fn: () => Promise<T>,
): Promise<T> {
  mkdirSync(binDir, { recursive: true })
  const shimPath = join(binDir, 'git')
  writeFileSync(
    shimPath,
    `#!/usr/bin/env bash
set -euo pipefail
ORIG_ARGS=("$@")
while [ "\${1:-}" = "-c" ] && [ $# -ge 2 ]; do
  shift 2
done
${scriptBody}
`,
    'utf8',
  )
  chmodSync(shimPath, 0o755)
  const prevPath = process.env.PATH ?? ''
  process.env.PATH = `${binDir}:${prevPath}`
  try {
    return await fn()
  } finally {
    process.env.PATH = prevPath
  }
}

async function waitUntil(predicate: () => boolean, timeoutMs = 4000): Promise<boolean> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    if (predicate()) return true
    await new Promise((r) => setTimeout(r, 15))
  }
  return predicate()
}

test('two distinct tickets overlap working-tree checkout outside withRepoLock for local and remote repos', async () => {
  const root = tempDir('sa-wt-checkout-overlap-')
  const realGit = resolveRealGit()
  const localRepo = join(root, 'local-repo')
  const bareRemote = join(root, 'remote.git')
  const workRoot = join(root, 'work')
  const barrierDir = join(root, 'barrier')
  mkdirSync(barrierDir, { recursive: true })

  initGitRepo(localRepo, { 'README.md': 'overlap-test\n', 'src/index.ts': 'export const x = 1\n' })
  execFileSync(realGit, ['clone', '--bare', localRepo, bareRemote], { stdio: 'ignore' })

  const localWtA = worktreeDirFor(workRoot, 'local-proj', 'local-a')
  const localWtB = worktreeDirFor(workRoot, 'local-proj', 'local-b')
  const gitWtA = worktreeDirFor(workRoot, 'remote-proj', 'git-a')
  const gitWtB = worktreeDirFor(workRoot, 'remote-proj', 'git-b')

  // When checkout --force runs for ticket A, touch *-a-entered and wait for *-b-entered.
  // If withRepoLock were held across checkout, ticket B could never reach checkout --force
  // and ticket A would time out.
  const shimScript = `
REAL_GIT=${JSON.stringify(realGit)}
BARRIER_DIR=${JSON.stringify(barrierDir)}
LOCAL_A=${JSON.stringify(localWtA)}
LOCAL_B=${JSON.stringify(localWtB)}
GIT_A=${JSON.stringify(gitWtA)}
GIT_B=${JSON.stringify(gitWtB)}

ORIG_ARGS=("$@")
while [ "\${1:-}" = "-c" ] && [ "$#" -ge 2 ]; do
  shift 2
done

if [ "\${1:-}" = "-C" ] && [ "\${3:-}" = "checkout" ] && [ "\${4:-}" = "--force" ]; then
  TARGET="\${2:-}"
  if [ "$TARGET" = "$LOCAL_A" ]; then
    touch "$BARRIER_DIR/local-a-entered"
    for _ in $(seq 1 300); do
      [ -f "$BARRIER_DIR/local-b-entered" ] && break
      sleep 0.01
    done
    [ -f "$BARRIER_DIR/local-b-entered" ] || { echo "local checkout barrier timeout" >&2; exit 1; }
  elif [ "$TARGET" = "$LOCAL_B" ]; then
    touch "$BARRIER_DIR/local-b-entered"
  elif [ "$TARGET" = "$GIT_A" ]; then
    touch "$BARRIER_DIR/git-a-entered"
    for _ in $(seq 1 300); do
      [ -f "$BARRIER_DIR/git-b-entered" ] && break
      sleep 0.01
    done
    [ -f "$BARRIER_DIR/git-b-entered" ] || { echo "git checkout barrier timeout" >&2; exit 1; }
  elif [ "$TARGET" = "$GIT_B" ]; then
    touch "$BARRIER_DIR/git-b-entered"
  fi
fi
exec "$REAL_GIT" "\${ORIG_ARGS[@]}"
`

  await withGitShim(join(root, 'bin'), shimScript, async () => {
    const localWs: Extract<ProjectWorkspace, { kind: 'local' }> = {
      kind: 'local',
      name: 'local-proj',
      path: localRepo,
      isolation: 'worktree',
    }
    const [resLocalA, resLocalB] = await Promise.all([
      prepareLocalWorkspace({ workRoot, shortName: 'local-a', workspace: localWs }),
      prepareLocalWorkspace({ workRoot, shortName: 'local-b', workspace: localWs }),
    ])
    assert.equal(existsSync(join(barrierDir, 'local-a-entered')), true)
    assert.equal(existsSync(join(barrierDir, 'local-b-entered')), true)
    assert.equal(resLocalA.created, true)
    assert.equal(resLocalB.created, true)
    assert.equal(readFileSync(join(resLocalA.dir, 'README.md'), 'utf8'), 'overlap-test\n')
    assert.equal(readFileSync(join(resLocalB.dir, 'README.md'), 'utf8'), 'overlap-test\n')

    const gitWs: Extract<ProjectWorkspace, { kind: 'git' }> = {
      kind: 'git',
      name: 'remote-proj',
      gitUrl: `file://${bareRemote}`,
    }
    const [resGitA, resGitB] = await Promise.all([
      prepareGitWorkspace({ workRoot, shortName: 'git-a', workspace: gitWs }),
      prepareGitWorkspace({ workRoot, shortName: 'git-b', workspace: gitWs }),
    ])
    assert.equal(existsSync(join(barrierDir, 'git-a-entered')), true)
    assert.equal(existsSync(join(barrierDir, 'git-b-entered')), true)
    assert.equal(resGitA.created, true)
    assert.equal(resGitB.created, true)
    assert.equal(readFileSync(join(resGitA.dir, 'README.md'), 'utf8'), 'overlap-test\n')
    assert.equal(readFileSync(join(resGitB.dir, 'README.md'), 'utf8'), 'overlap-test\n')
  })
})

test('eight concurrent prepareGitWorkspace calls coalesce git fetch and same-ticket callers serialize via withWorktreeLock', async () => {
  const root = tempDir('sa-wt-fetch-coalesce-')
  const realGit = resolveRealGit()
  const seedRepo = join(root, 'seed')
  const bareRemote = join(root, 'remote.git')
  const workRoot = join(root, 'work')
  const fetchLog = join(root, 'fetch.log')
  const stateDir = join(root, 'state')
  mkdirSync(stateDir, { recursive: true })

  initGitRepo(seedRepo, { 'README.md': 'coalesce-v1\n' })
  execFileSync(realGit, ['clone', '--bare', seedRepo, bareRemote], { stdio: 'ignore' })

  const gitWs: Extract<ProjectWorkspace, { kind: 'git' }> = {
    kind: 'git',
    name: 'remote-burst',
    gitUrl: `file://${bareRemote}`,
  }

  // Warm up the bare mirror so the burst measures steady-state coalescing.
  await prepareGitWorkspace({ workRoot, shortName: 'warmup', workspace: gitWs })

  const sameWt = worktreeDirFor(workRoot, 'remote-burst', 'same-git-ticket')
  const shimScript = `
REAL_GIT=${JSON.stringify(realGit)}
FETCH_LOG=${JSON.stringify(fetchLog)}
STATE_DIR=${JSON.stringify(stateDir)}
SAME_WT=${JSON.stringify(sameWt)}

ORIG_ARGS=("$@")
while [ "\${1:-}" = "-c" ] && [ "$#" -ge 2 ]; do
  shift 2
done

if [ "\${1:-}" = "--git-dir" ] && [ "\${3:-}" = "fetch" ] && [ "\${4:-}" = "--prune" ]; then
  echo "fetch" >> "$FETCH_LOG"
  sleep 0.15
fi

if [ "\${1:-}" = "-C" ] && [ "\${2:-}" = "$SAME_WT" ] && [ "\${3:-}" = "checkout" ] && [ "\${4:-}" = "--force" ]; then
  touch "$STATE_DIR/same-checkout-entered"
  for _ in $(seq 1 300); do
    [ -f "$STATE_DIR/release-same-checkout" ] && break
    sleep 0.01
  done
fi

exec "$REAL_GIT" "\${ORIG_ARGS[@]}"
`

  await withGitShim(join(root, 'bin'), shimScript, async () => {
    const results = await Promise.all(
      Array.from({ length: 8 }, (_, i) =>
        prepareGitWorkspace({ workRoot, shortName: `burst-${i}`, workspace: gitWs }),
      ),
    )

    const fetchLines = readFileSync(fetchLog, 'utf8').trim().split('\n').filter(Boolean)
    assert.equal(
      fetchLines.length,
      1,
      `expected exactly 1 coalesced git fetch --prune origin across 8 concurrent callers, got ${fetchLines.length}`,
    )

    const dirs = new Set(results.map((r) => r.dir))
    assert.equal(dirs.size, 8)
    for (let i = 0; i < 8; i++) {
      assert.equal(results[i].created, true)
      assert.equal(results[i].isolated, true)
      assert.equal(readFileSync(join(results[i].dir, 'README.md'), 'utf8'), 'coalesce-v1\n')
      assert.equal(
        git(results[i].dir, 'rev-parse', '--abbrev-ref', 'HEAD'),
        worktreeBranchName(`burst-${i}`),
      )
    }

    // Same-ticket prepareGitWorkspace callers must wait until checkout --force completes.
    let sameBResolvedEarly = false
    const sameA = prepareGitWorkspace({ workRoot, shortName: 'same-git-ticket', workspace: gitWs })
    const entered = await waitUntil(() => existsSync(join(stateDir, 'same-checkout-entered')))
    assert.equal(entered, true, 'expected sameA to enter checkout --force')

    const sameB = prepareGitWorkspace({
      workRoot,
      shortName: 'same-git-ticket',
      workspace: gitWs,
    }).then((res) => {
      if (!existsSync(join(stateDir, 'release-same-checkout'))) sameBResolvedEarly = true
      assert.equal(readFileSync(join(res.dir, 'README.md'), 'utf8'), 'coalesce-v1\n')
      return res
    })

    await new Promise((r) => setTimeout(r, 40))
    assert.equal(sameBResolvedEarly, false, 'sameB must wait for sameA checkout --force to finish')
    writeFileSync(join(stateDir, 'release-same-checkout'), 'ok\n', 'utf8')

    const [resA, resB] = await Promise.all([sameA, sameB])
    assert.equal(resA.dir, resB.dir)
    assert.equal([resA.created, resB.created].filter(Boolean).length, 1)
  })
})

test('cleanupTicketWorktree deletes worktree directory outside withRepoLock and prunes under lock', async () => {
  const root = tempDir('sa-wt-cleanup-lock-')
  const localRepo = join(root, 'local-repo')
  const bareRemote = join(root, 'remote.git')
  const workRoot = join(root, 'work')
  initGitRepo(localRepo, { 'README.md': 'cleanup-test\n' })
  execFileSync('git', ['clone', '--bare', localRepo, bareRemote], { stdio: 'ignore' })

  const localWs: Extract<ProjectWorkspace, { kind: 'local' }> = {
    kind: 'local',
    name: 'local-clean',
    path: localRepo,
    isolation: 'worktree',
  }
  const localPrepared = await prepareLocalWorkspace({
    workRoot,
    shortName: 'clean-local',
    workspace: localWs,
  })
  assert.equal(existsSync(localPrepared.dir), true)

  const repoRoot = git(localRepo, 'rev-parse', '--show-toplevel')
  let localCleanupPromise!: Promise<void>
  await withRepoLock(repoRoot, async () => {
    localCleanupPromise = cleanupTicketWorktree({
      workRoot,
      shortName: 'clean-local',
      workspace: localWs,
    })
    const deletedWhileLocked = await waitUntil(() => !existsSync(localPrepared.dir))
    assert.equal(
      deletedWhileLocked,
      true,
      'expected local worktree directory to be deleted while withRepoLock is held',
    )
  })
  await localCleanupPromise
  assert.doesNotMatch(
    git(localRepo, 'worktree', 'list', '--porcelain'),
    new RegExp(localPrepared.dir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  )

  const gitUrl = `file://${bareRemote}`
  const gitWs: Extract<ProjectWorkspace, { kind: 'git' }> = {
    kind: 'git',
    name: 'git-clean',
    gitUrl,
  }
  const gitPrepared = await prepareGitWorkspace({
    workRoot,
    shortName: 'clean-git',
    workspace: gitWs,
  })
  assert.equal(existsSync(gitPrepared.dir), true)

  const mirrorDir = bareMirrorDirFor(workRoot, gitUrl)
  let gitCleanupPromise!: Promise<void>
  await withRepoLock(mirrorDir, async () => {
    gitCleanupPromise = cleanupTicketWorktree({
      workRoot,
      shortName: 'clean-git',
      workspace: gitWs,
    })
    const deletedWhileLocked = await waitUntil(() => !existsSync(gitPrepared.dir))
    assert.equal(
      deletedWhileLocked,
      true,
      'expected git mirror worktree directory to be deleted while withRepoLock is held',
    )
  })
  await gitCleanupPromise
  const mirrorWorktrees = execFileSync(
    'git',
    ['--git-dir', mirrorDir, 'worktree', 'list', '--porcelain'],
    {
      encoding: 'utf8',
    },
  )
  assert.doesNotMatch(
    mirrorWorktrees,
    new RegExp(gitPrepared.dir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  )
})

test('failed second-phase checkout cleans up directory and admin entry for clean retry, and stale admin entries self-heal', async () => {
  const root = tempDir('sa-wt-checkout-retry-')
  const realGit = resolveRealGit()
  const repoDir = join(root, 'repo')
  const workRoot = join(root, 'work')
  const failOnceMarker = join(root, 'failed-once')
  initGitRepo(repoDir, { 'README.md': 'retry-ok\n' })

  const ws: Extract<ProjectWorkspace, { kind: 'local' }> = {
    kind: 'local',
    name: 'repo',
    path: repoDir,
    isolation: 'worktree',
  }
  const failWt = worktreeDirFor(workRoot, 'repo', 'fail-checkout')

  const shimScript = `
REAL_GIT=${JSON.stringify(realGit)}
FAIL_WT=${JSON.stringify(failWt)}
FAIL_ONCE=${JSON.stringify(failOnceMarker)}

ORIG_ARGS=("$@")
while [ "\${1:-}" = "-c" ] && [ "$#" -ge 2 ]; do
  shift 2
done

if [ "\${1:-}" = "-C" ] && [ "\${2:-}" = "$FAIL_WT" ] && [ "\${3:-}" = "checkout" ] && [ "\${4:-}" = "--force" ]; then
  if [ ! -f "$FAIL_ONCE" ]; then
    touch "$FAIL_ONCE"
    echo "simulated checkout failure" >&2
    exit 1
  fi
fi
exec "$REAL_GIT" "\${ORIG_ARGS[@]}"
`

  await withGitShim(join(root, 'bin'), shimScript, async () => {
    await assert.rejects(
      prepareLocalWorkspace({ workRoot, shortName: 'fail-checkout', workspace: ws }),
    )
    assert.equal(existsSync(failWt), false, 'failed checkout must remove worktree directory')
    assert.doesNotMatch(
      git(repoDir, 'worktree', 'list', '--porcelain'),
      new RegExp(failWt.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
      'failed checkout must prune .git/worktrees admin entry',
    )

    // Subsequent retry succeeds cleanly.
    const retried = await prepareLocalWorkspace({
      workRoot,
      shortName: 'fail-checkout',
      workspace: ws,
    })
    assert.equal(retried.created, true)
    assert.equal(readFileSync(join(retried.dir, 'README.md'), 'utf8'), 'retry-ok\n')
  })

  // Stale worktree admin entry (directory manually deleted without prune) self-heals on retry.
  const staleFirst = await prepareLocalWorkspace({
    workRoot,
    shortName: 'stale-ticket',
    workspace: ws,
  })
  rmSync(staleFirst.dir, { recursive: true, force: true })
  assert.match(
    git(repoDir, 'worktree', 'list', '--porcelain'),
    new RegExp(staleFirst.dir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  )

  const staleRetried = await prepareLocalWorkspace({
    workRoot,
    shortName: 'stale-ticket',
    workspace: ws,
  })
  assert.equal(staleRetried.created, true)
  assert.equal(readFileSync(join(staleRetried.dir, 'README.md'), 'utf8'), 'retry-ok\n')
})

test('fetchMirror waits for withRepoLock(mirrorDir) before running git fetch while coalescing concurrent callers', async () => {
  const root = tempDir('sa-wt-fetch-lock-')
  const realGit = resolveRealGit()
  const seedRepo = join(root, 'seed')
  const bareRemote = join(root, 'remote.git')
  const workRoot = join(root, 'work')
  const fetchLog = join(root, 'fetch.log')

  initGitRepo(seedRepo, { 'README.md': 'lock-v1\n' })
  execFileSync(realGit, ['clone', '--bare', seedRepo, bareRemote], { stdio: 'ignore' })

  const gitUrl = `file://${bareRemote}`
  const gitWs: Extract<ProjectWorkspace, { kind: 'git' }> = {
    kind: 'git',
    name: 'remote-lock',
    gitUrl,
  }

  // Warm up the bare mirror so ensureBareMirror takes the fast path.
  await prepareGitWorkspace({ workRoot, shortName: 'warmup', workspace: gitWs })
  const mirrorDir = bareMirrorDirFor(workRoot, gitUrl)

  const shimScript = `
REAL_GIT=${JSON.stringify(realGit)}
FETCH_LOG=${JSON.stringify(fetchLog)}

ORIG_ARGS=("$@")
while [ "\${1:-}" = "-c" ] && [ "$#" -ge 2 ]; do
  shift 2
done

if [ "\${1:-}" = "--git-dir" ] && [ "\${3:-}" = "fetch" ] && [ "\${4:-}" = "--prune" ]; then
  echo "fetch" >> "$FETCH_LOG"
  sleep 0.1
fi

exec "$REAL_GIT" "\${ORIG_ARGS[@]}"
`

  await withGitShim(join(root, 'bin'), shimScript, async () => {
    let pendingPair!: Promise<
      [
        Awaited<ReturnType<typeof prepareGitWorkspace>>,
        Awaited<ReturnType<typeof prepareGitWorkspace>>,
      ]
    >
    await withRepoLock(mirrorDir, async () => {
      pendingPair = Promise.all([
        prepareGitWorkspace({ workRoot, shortName: 'locked-fetch-a', workspace: gitWs }),
        prepareGitWorkspace({ workRoot, shortName: 'locked-fetch-b', workspace: gitWs }),
      ])
      await new Promise((r) => setTimeout(r, 80))
      assert.equal(
        existsSync(fetchLog),
        false,
        'git fetch --prune origin must wait for withRepoLock(mirrorDir)',
      )
    })

    const [resA, resB] = await pendingPair
    assert.equal(resA.created, true)
    assert.equal(resB.created, true)
    const fetchLines = readFileSync(fetchLog, 'utf8').trim().split('\n').filter(Boolean)
    assert.equal(
      fetchLines.length,
      1,
      `expected 1 coalesced fetch after lock release, got ${fetchLines.length}`,
    )
  })
})

test('cleanupTicketWorktree unlocks and prunes a manually locked worktree', async () => {
  const root = tempDir('sa-wt-locked-cleanup-')
  const repoDir = join(root, 'repo')
  const workRoot = join(root, 'work')
  initGitRepo(repoDir, { 'README.md': 'locked\n' })

  const ws: Extract<ProjectWorkspace, { kind: 'local' }> = {
    kind: 'local',
    name: 'repo',
    path: repoDir,
    isolation: 'worktree',
  }
  const prepared = await prepareLocalWorkspace({
    workRoot,
    shortName: 'locked-ticket',
    workspace: ws,
  })
  git(repoDir, 'worktree', 'lock', prepared.dir)
  assert.match(git(repoDir, 'worktree', 'list', '--porcelain'), /locked/)

  await cleanupTicketWorktree({
    workRoot,
    shortName: 'locked-ticket',
    workspace: ws,
  })

  assert.equal(existsSync(prepared.dir), false)
  assert.doesNotMatch(
    git(repoDir, 'worktree', 'list', '--porcelain'),
    new RegExp(prepared.dir.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')),
  )
})
