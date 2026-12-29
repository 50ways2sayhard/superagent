import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { Runner } from '../../src/adapters/runner/runner.ts'
import {
  captureGitCheckpoint,
  countTreeChangedFiles,
  diffGitCheckpoint,
} from '../../src/adapters/runner/checkpoints.ts'
import {
  extractPromptSnippet,
  insertCheckpoint,
  pruneExcessCheckpoints,
} from '../../src/hub/repos/checkpoints.ts'
import { openStore } from '../../src/hub/store/db.ts'
import type { AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'
import { clientHub } from '../support/client-hub.ts'
import { tempDir } from '../support/tmp.ts'

function git(cwd: string, ...args: string[]): string {
  return execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8' }).trim()
}

function initRepo(prefix: string): string {
  const dir = tempDir(prefix)
  git(dir, 'init')
  git(dir, 'config', 'user.email', 'dev@example.com')
  git(dir, 'config', 'user.name', 'Dev')
  writeFileSync(join(dir, 'app.txt'), 'initial\n')
  git(dir, 'add', '-A')
  git(dir, 'commit', '-m', 'init')
  return dir
}

async function waitForTicketPhase(
  call: (
    path: string,
    body: unknown,
    token?: string | null,
  ) => Promise<{ status: number; body: any }>,
  ticketId: string,
  predicate: (phase: string) => boolean,
  timeoutMs = 5000,
): Promise<void> {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const res = await call('/api/v1/tickets', {})
    const ticket = (res.body.tickets as { id: string; phase: string }[]).find(
      (t) => t.id === ticketId,
    )
    if (ticket && predicate(ticket.phase)) return
    await new Promise((r) => setTimeout(r, 25))
  }
  throw new Error(`timed out waiting for ticket ${ticketId}`)
}

test('Hub HTTP API persists checkpoints, enforces ownership, and supports undo via pre-rewind safety checkpoint', async (t) => {
  const repo = initRepo('sa-hub-cp-')
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repo }]
  let turn = 0
  const agent = new ScriptedAgent((ctx) => {
    turn++
    writeFileSync(join(ctx.dir, 'app.txt'), `turn-${turn}\n`)
    writeFileSync(join(ctx.dir, `turn-${turn}.txt`), `created-in-turn-${turn}\n`)
    return [{ type: 'report', status: 'ready', summary: `Turn ${turn} done` }]
  })

  const h = await clientHub(t, { agent, overrides: { projects } })
  const carolToken = h.hub.users.add('carol')

  const askRes = await h.call('/api/v1/ask', {
    text: '@demo make first change',
    requestId: 'req-cp-1',
  })
  assert.equal(askRes.status, 200)
  // Wait for ticket to be created and finish its turn.
  let ticketId = ''
  const deadline = Date.now() + 5000
  while (!ticketId && Date.now() < deadline) {
    const list = await h.call('/api/v1/tickets', {})
    const first = (list.body.tickets as { id: string }[])[0]
    if (first) ticketId = first.id
    else await new Promise((r) => setTimeout(r, 20))
  }
  assert.ok(ticketId)
  await waitForTicketPhase(h.call, ticketId, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  const workDir = agent.starts[0].dir
  assert.equal(readFileSync(join(workDir, 'app.txt'), 'utf8'), 'turn-1\n')
  assert.equal(existsSync(join(workDir, 'turn-1.txt')), true)
  assert.equal(readFileSync(join(repo, 'app.txt'), 'utf8'), 'initial\n')

  // Non-initiator non-admin cannot list or rewind.
  const deniedList = await h.call('/api/v1/tickets/checkpoints', { ticketId }, carolToken)
  assert.equal(deniedList.status, 403)

  const deniedRewind = await h.call('/api/v1/tickets/rewind', { ticketId }, carolToken)
  assert.equal(deniedRewind.status, 403)

  // Initiator lists checkpoints -> sees 1 turn checkpoint with filesChanged=true.
  const listed = await h.call('/api/v1/tickets/checkpoints', { ticketId }, h.tokens.alice)
  assert.equal(listed.status, 200)
  assert.equal(listed.body.isGitWorkspace, true)
  assert.equal(listed.body.checkpoints.length, 1)
  const cp1 = listed.body.checkpoints[0]
  assert.equal(cp1.kind, 'turn')
  assert.equal(cp1.filesChanged, true)

  // Rewind to pre-turn-1 checkpoint.
  const rewound = await h.call(
    '/api/v1/tickets/rewind',
    { ticketId, checkpointId: cp1.id },
    h.tokens.alice,
  )
  assert.equal(rewound.status, 200)
  assert.equal(rewound.body.restoredCheckpoint.id, cp1.id)
  assert.equal(rewound.body.safetyCheckpoint.kind, 'pre_rewind')

  // Workspace is back to initial state!
  assert.equal(readFileSync(join(workDir, 'app.txt'), 'utf8'), 'initial\n')
  assert.equal(existsSync(join(workDir, 'turn-1.txt')), false)

  // Safety checkpoint is listed and can be restored to undo the rewind!
  const afterRewindList = await h.call('/api/v1/tickets/checkpoints', { ticketId }, h.tokens.alice)
  assert.equal(afterRewindList.status, 200)
  assert.equal(afterRewindList.body.checkpoints.length, 2)
  assert.equal(afterRewindList.body.checkpoints[0].id, rewound.body.safetyCheckpoint.id)

  const undoRewind = await h.call(
    '/api/v1/tickets/rewind',
    { ticketId, checkpointId: rewound.body.safetyCheckpoint.id },
    h.tokens.alice,
  )
  assert.equal(undoRewind.status, 200)
  assert.equal(readFileSync(join(workDir, 'app.txt'), 'utf8'), 'turn-1\n')
  assert.equal(existsSync(join(workDir, 'turn-1.txt')), true)
})

test('Rewind returns 409 conflict while an assignment is actively running and succeeds after stopping', async (t) => {
  const repo = initRepo('sa-hub-cp-busy-')
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repo }]
  let releaseTurn!: () => void
  const turnGate = new Promise<void>((r) => {
    releaseTurn = r
  })
  t.after(() => releaseTurn())

  const agent = new ScriptedAgent(() => [])
  agent.events = async function* (): AsyncIterable<AgentEvent> {
    yield { type: 'text', text: 'working...' }
    await turnGate
    yield { type: 'report', status: 'ready', summary: 'done' }
  }

  const h = await clientHub(t, { agent, overrides: { projects } })
  await h.call('/api/v1/ask', { text: '@demo long running turn', requestId: 'req-busy-1' })

  let ticketId = ''
  const deadline = Date.now() + 5000
  while (!ticketId && Date.now() < deadline) {
    const list = await h.call('/api/v1/tickets', {})
    const first = (list.body.tickets as { id: string; phase: string }[])[0]
    if (first && first.phase === 'working') ticketId = first.id
    else await new Promise((r) => setTimeout(r, 20))
  }
  assert.ok(ticketId)

  const conflict = await h.call('/api/v1/tickets/rewind', { ticketId }, h.tokens.alice)
  assert.equal(conflict.status, 409)
  assert.match(conflict.body.error, /stop/i)

  // Stop the ticket and verify rewind now succeeds.
  const stopped = await h.call('/api/v1/stop', { ticketId }, h.tokens.alice)
  assert.equal(stopped.status, 200)
  releaseTurn()
  await waitForTicketPhase(h.call, ticketId, (p) => p !== 'working' && p !== 'working/queued')

  const ok = await h.call('/api/v1/tickets/rewind', { ticketId }, h.tokens.alice)
  assert.equal(ok.status, 200)
  assert.equal(ok.body.ok, true)
})

test('Retention cap retains at most 100 checkpoints per ticket and prunes older private Git refs without touching active branch', async (t) => {
  const repo = initRepo('sa-cp-retain-')
  const dbPath = tempDbPath()
  const db = openStore(dbPath)
  t.after(() => db.close())

  const runner = new Runner({ agent: new ScriptedAgent(() => []), workRoot: tempDir('sa-ret-w-') })
  const baseCp = await captureGitCheckpoint({
    dir: repo,
    ticketId: 'T-retain',
    kind: 'turn',
    now: 1_700_000_000_000,
  })
  assert.ok(baseCp)

  const refs: string[] = [baseCp.ref]
  insertCheckpoint(db, {
    id: baseCp.id,
    ticketId: 'T-retain',
    assignmentId: 'A-0',
    ref: baseCp.ref,
    commitSha: baseCp.commitSha,
    treeSha: baseCp.treeSha,
    workspaceDir: baseCp.workspaceDir,
    kind: 'turn',
    createdAt: baseCp.createdAt,
  })

  const updateLines: string[] = []
  for (let i = 1; i < 105; i++) {
    const id = `cp_retain_${String(i).padStart(3, '0')}`
    const ref = `refs/superagent/checkpoints/T-retain/${id}`
    refs.push(ref)
    updateLines.push(`update ${ref} ${baseCp.commitSha}`)
    insertCheckpoint(db, {
      id,
      ticketId: 'T-retain',
      assignmentId: `A-${i}`,
      ref,
      commitSha: baseCp.commitSha,
      treeSha: baseCp.treeSha,
      workspaceDir: baseCp.workspaceDir,
      kind: 'turn',
      createdAt: 1_700_000_000_000 + i,
    })
  }
  execFileSync('git', ['update-ref', '--stdin'], {
    cwd: repo,
    input: `${updateLines.join('\n')}\n`,
    encoding: 'utf8',
  })

  const pruned = pruneExcessCheckpoints(db, 'T-retain', 100)
  assert.equal(pruned.length, 5)
  await runner.deleteCheckpointRefs({
    workspaceDir: repo,
    refs: pruned.map((p) => p.ref),
  })

  const remainingRefs = git(
    repo,
    'for-each-ref',
    '--format=%(refname)',
    'refs/superagent/checkpoints/',
  )
    .split('\n')
    .filter(Boolean)
  assert.equal(remainingRefs.length, 100)

  // Oldest 5 refs were deleted; newest 100 remain; active branch is untouched.
  for (const oldRef of refs.slice(0, 5)) {
    assert.ok(!remainingRefs.includes(oldRef))
  }
  assert.ok(git(repo, 'log', '--oneline').includes('init'))
})

test('diffGitCheckpoint computes structured diff, omits binary contents, enforces maxBytes cap, and leaves HEAD/.git/index untouched', async () => {
  const repo = initRepo('sa-cp-diff-')
  writeFileSync(join(repo, 'keep-and-restore.txt'), 'will-be-deleted-later\n')
  writeFileSync(join(repo, 'asset.bin'), Buffer.from([0x00, 0x01, 0x02, 0xff, 0xfe]))
  git(repo, 'add', '-A')
  git(repo, 'commit', '-m', 'seed')

  const cp = await captureGitCheckpoint({
    dir: repo,
    ticketId: 'T-diff',
    kind: 'turn',
    now: 1_700_000_000_000,
  })
  assert.ok(cp)

  // Modify working tree after checkpoint:
  // - modify app.txt
  // - add extra.txt (so restoring checkpoint deletes extra.txt)
  // - delete keep-and-restore.txt (so restoring checkpoint adds keep-and-restore.txt)
  // - modify binary asset.bin
  writeFileSync(join(repo, 'app.txt'), 'changed-line-1\nchanged-line-2\n')
  writeFileSync(join(repo, 'extra.txt'), 'new-file-content\n')
  unlinkSync(join(repo, 'keep-and-restore.txt'))
  writeFileSync(join(repo, 'asset.bin'), Buffer.from([0x00, 0x09, 0x08, 0x07, 0x00, 0xaa]))

  const headBefore = git(repo, 'rev-parse', 'HEAD')
  const indexBefore = readFileSync(join(repo, '.git', 'index'))

  const diff = await diffGitCheckpoint({
    workspaceDir: repo,
    ref: cp.ref,
  })

  // HEAD and .git/index must be completely untouched.
  assert.equal(git(repo, 'rev-parse', 'HEAD'), headBefore)
  assert.deepEqual(readFileSync(join(repo, '.git', 'index')), indexBefore)

  assert.equal(diff.ok, true)
  assert.equal(diff.truncated, false)

  const byPath = new Map(diff.files.map((f) => [f.path, f]))
  assert.equal(byPath.get('app.txt')?.status, 'modified')
  assert.equal(byPath.get('app.txt')?.binary, false)
  assert.match(byPath.get('app.txt')?.diff ?? '', /-initial/)
  assert.match(byPath.get('app.txt')?.diff ?? '', /\+changed-line-1/)

  assert.equal(byPath.get('extra.txt')?.status, 'added')
  assert.equal(byPath.get('keep-and-restore.txt')?.status, 'deleted')

  const bin = byPath.get('asset.bin')
  assert.ok(bin)
  assert.equal(bin.binary, true)
  assert.equal(bin.diff, '')
  assert.equal(bin.additions, 0)
  assert.equal(bin.deletions, 0)

  // Verify bounded payload truncation.
  writeFileSync(join(repo, 'big.txt'), `${'x'.repeat(200)}\n`.repeat(30))
  const truncated = await diffGitCheckpoint({
    workspaceDir: repo,
    ref: cp.ref,
    maxBytes: 256,
  })
  assert.equal(truncated.ok, true)
  assert.equal(truncated.truncated, true)
  const totalDiffBytes = truncated.files.reduce(
    (sum, f) => sum + Buffer.byteLength(f.diff, 'utf8'),
    0,
  )
  assert.ok(totalDiffBytes <= 256, `expected <= 256 bytes, got ${totalDiffBytes}`)
})

test('Hub HTTP API tickets/checkpoint-diff returns structured diff, prompt metadata, and enforces authz', async (t) => {
  const repo = initRepo('sa-hub-cp-diff-')
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repo }]
  const agent = new ScriptedAgent((ctx) => {
    writeFileSync(join(ctx.dir, 'app.txt'), 'updated-by-agent\nsecond-line\n')
    writeFileSync(join(ctx.dir, 'created.txt'), 'hello\n')
    return [{ type: 'report', status: 'ready', summary: 'Updated app.txt' }]
  })

  const h = await clientHub(t, { agent, overrides: { projects } })
  const carolToken = h.hub.users.add('carol')

  const askRes = await h.call('/api/v1/ask', {
    text: '@demo add retry backoff to API client',
    requestId: 'req-cp-diff-1',
  })
  assert.equal(askRes.status, 200)

  let ticketId = ''
  const deadline = Date.now() + 5000
  while (!ticketId && Date.now() < deadline) {
    const list = await h.call('/api/v1/tickets', {})
    const first = (list.body.tickets as { id: string }[])[0]
    if (first) ticketId = first.id
    else await new Promise((r) => setTimeout(r, 20))
  }
  assert.ok(ticketId)
  await waitForTicketPhase(h.call, ticketId, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  const listed = await h.call('/api/v1/tickets/checkpoints', { ticketId }, h.tokens.alice)
  assert.equal(listed.status, 200)
  const cp = listed.body.checkpoints[0]
  assert.equal(cp.changedFileCount, 2)
  assert.match(cp.promptSnippet, /add retry backoff to API client/)

  // Missing checkpointId -> 400
  const missing = await h.call('/api/v1/tickets/checkpoint-diff', { ticketId }, h.tokens.alice)
  assert.equal(missing.status, 400)

  // Unknown checkpointId -> 404
  const notFound = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: 'cp_does_not_exist' },
    h.tokens.alice,
  )
  assert.equal(notFound.status, 404)

  // Non-initiator non-admin -> 403
  const denied = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: cp.id },
    carolToken,
  )
  assert.equal(denied.status, 403)

  // Initiator -> 200 with structured diff
  const diffRes = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: cp.id },
    h.tokens.alice,
  )
  assert.equal(diffRes.status, 200)
  assert.equal(diffRes.body.ticketId, ticketId)
  assert.equal(diffRes.body.checkpointId, cp.id)
  assert.equal(diffRes.body.truncated, false)
  assert.equal(diffRes.body.files.length, 2)
  const appDiff = (diffRes.body.files as { path: string; status: string; diff: string }[]).find(
    (f) => f.path === 'app.txt',
  )
  assert.ok(appDiff)
  assert.equal(appDiff.status, 'modified')
  assert.match(appDiff.diff, /-initial/)
  assert.match(appDiff.diff, /\+updated-by-agent/)

  // Turn 1 trigger input carries initial work assignmentId for deterministic inline rewind linkage.
  const msgsRes = await h.call('/api/v1/messages', { ticketId }, h.tokens.alice)
  assert.equal(msgsRes.status, 200)
  const triggerInput = (msgsRes.body.inputs as { id: string; assignmentId?: string }[]).find(
    (inp) => inp.id.startsWith('trigger:'),
  )
  assert.ok(triggerInput)
  assert.equal(triggerInput.assignmentId, cp.assignmentId)
})

test('tickets/checkpoint-diff blocks readonly_debug, restricts secret data-class, and filters sensitive files for non-admins', async (t) => {
  const repo = initRepo('sa-hub-cp-sec-')
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repo }]
  const agent = new ScriptedAgent((ctx) => {
    writeFileSync(join(ctx.dir, 'app.txt'), 'safe-change\n')
    writeFileSync(join(ctx.dir, '.env'), 'API_SECRET=super-secret-value\n')
    writeFileSync(join(ctx.dir, 'id_rsa'), 'PRIVATE KEY DATA\n')
    return [{ type: 'report', status: 'ready', summary: 'Done' }]
  })

  const h = await clientHub(t, { agent, overrides: { projects, allowlist: ['alice', 'bob'] } })
  const readonlyToken = h.hub.users.add('dbg-observer', { scope: 'readonly_debug' })
  const adminToken = h.tokens.alice
  const initiatorToken = h.tokens.bob

  const askRes = await h.call(
    '/api/v1/ask',
    {
      text: '@demo rotate config',
      requestId: 'req-cp-sec-1',
    },
    initiatorToken,
  )
  assert.equal(askRes.status, 200)

  let ticketId = ''
  const deadline = Date.now() + 5000
  while (!ticketId && Date.now() < deadline) {
    const list = await h.call('/api/v1/tickets', {}, adminToken)
    const first = (list.body.tickets as { id: string }[])[0]
    if (first) ticketId = first.id
    else await new Promise((r) => setTimeout(r, 20))
  }
  assert.ok(ticketId)
  await waitForTicketPhase(h.call, ticketId, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  const listed = await h.call('/api/v1/tickets/checkpoints', { ticketId }, initiatorToken)
  assert.equal(listed.status, 200)
  const cp = listed.body.checkpoints[0]

  // 1. readonly_debug is rejected on tickets/checkpoint-diff (403).
  const readonlyDiff = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: cp.id },
    readonlyToken,
  )
  assert.equal(readonlyDiff.status, 403)

  // 2. Non-admin initiator has sensitive files (.env, id_rsa) filtered out.
  const bobDiff = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: cp.id },
    initiatorToken,
  )
  assert.equal(bobDiff.status, 200)
  const bobPaths = (bobDiff.body.files as { path: string }[]).map((f) => f.path)
  assert.deepEqual(bobPaths, ['app.txt'])

  // Admin can inspect all files including sensitive ones.
  const adminDiff = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: cp.id },
    adminToken,
  )
  assert.equal(adminDiff.status, 200)
  const adminPaths = (adminDiff.body.files as { path: string }[]).map((f) => f.path).sort()
  assert.deepEqual(adminPaths, ['.env', 'app.txt', 'id_rsa'])

  // 3. Mark ticket as secret data-class: omit promptSnippet for non-admins & readonly_debug,
  //    and block tickets/checkpoint-diff for non-admins (403) while allowing admins.
  const db = openStore(h.dbPath)
  try {
    const rawRow = db.prepare('SELECT placement FROM ticket WHERE id = ?').get(ticketId) as {
      placement: string
    }
    const placement = JSON.parse(rawRow.placement) as Record<string, unknown>
    placement.dataClass = 'secret'
    db.prepare('UPDATE ticket SET placement = ? WHERE id = ?').run(
      JSON.stringify(placement),
      ticketId,
    )
  } finally {
    db.close()
  }

  const secretListBob = await h.call('/api/v1/tickets/checkpoints', { ticketId }, initiatorToken)
  assert.equal(secretListBob.status, 200)
  assert.equal(secretListBob.body.checkpoints[0].promptSnippet, undefined)

  const secretListReadonly = await h.call(
    '/api/v1/tickets/checkpoints',
    { ticketId },
    readonlyToken,
  )
  assert.equal(secretListReadonly.status, 200)
  assert.equal(secretListReadonly.body.checkpoints[0].promptSnippet, undefined)

  const secretListAdmin = await h.call('/api/v1/tickets/checkpoints', { ticketId }, adminToken)
  assert.equal(secretListAdmin.status, 200)
  assert.match(secretListAdmin.body.checkpoints[0].promptSnippet, /rotate config/)

  const secretDiffBob = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: cp.id },
    initiatorToken,
  )
  assert.equal(secretDiffBob.status, 403)

  const secretDiffAdmin = await h.call(
    '/api/v1/tickets/checkpoint-diff',
    { ticketId, checkpointId: cp.id },
    adminToken,
  )
  assert.equal(secretDiffAdmin.status, 200)
})

test('diffGitCheckpoint leaves .git/objects untouched, handles diff.noprefix and glob filenames, and validates SHAs', async () => {
  const repo = initRepo('sa-cp-ro-obj-')
  git(repo, 'config', 'diff.noprefix', 'true')
  git(repo, 'config', 'diff.mnemonicPrefix', 'true')

  const cp = await captureGitCheckpoint({ dir: repo, ticketId: 'T-ro', kind: 'turn' })
  assert.ok(cp)

  writeFileSync(join(repo, 'app.txt'), 'changed-content\n')
  writeFileSync(join(repo, 'foo[1].txt'), 'bracket-file\n')

  const listGitObjects = (dir: string): string[] => {
    const objDir = join(dir, '.git', 'objects')
    const out: string[] = []
    for (const entry of readdirSync(objDir)) {
      if (entry === 'info' || entry === 'pack') continue
      for (const file of readdirSync(join(objDir, entry))) {
        out.push(`${entry}/${file}`)
      }
    }
    return out.sort()
  }

  const objectsBefore = listGitObjects(repo)
  const diff = await diffGitCheckpoint({ workspaceDir: repo, ref: cp.ref })
  const objectsAfter = listGitObjects(repo)

  assert.deepEqual(objectsAfter, objectsBefore)
  assert.equal(diff.ok, true)
  const byPath = new Map(diff.files.map((f) => [f.path, f]))
  assert.match(byPath.get('app.txt')?.diff ?? '', /\+changed-content/)
  assert.match(byPath.get('foo[1].txt')?.diff ?? '', /\+bracket-file/)

  // Invalid / option-like tree SHAs must be rejected safely.
  assert.equal(await countTreeChangedFiles(repo, '--output=/tmp/pwn', cp.treeSha), null)
  assert.equal(await countTreeChangedFiles(repo, cp.treeSha, '-p'), null)
})

test('extractPromptSnippet skips attachments/memory/decision_log and prefers user text over superagent steer notes', () => {
  const context = JSON.stringify([
    { source: 'cli', text: 'Fix login timeout bug' },
    { source: 'file', text: 'Pasted image: /Users/alice/secret.png' },
    { source: 'decision_log', text: 'Decision: keep retries' },
    { source: 'memory_confirmed', text: 'Confirmed memory note' },
    { source: 'memory_note', text: 'Ephemeral memory note' },
    { source: 'superagent', text: 'Internal role steer note' },
  ])
  assert.equal(extractPromptSnippet('fallback prompt', context), 'Fix login timeout bug')

  const steerOnly = JSON.stringify([
    { source: 'file', text: 'Pasted image: /Users/alice/secret.png' },
    { source: 'superagent', text: 'Internal role steer note' },
  ])
  assert.equal(extractPromptSnippet('fallback prompt', steerOnly), 'Internal role steer note')
})
