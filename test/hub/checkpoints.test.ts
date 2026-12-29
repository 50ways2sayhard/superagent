import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { captureGitCheckpoint } from '../../src/adapters/runner/checkpoints.ts'
import { insertCheckpoint, pruneExcessCheckpoints } from '../../src/hub/repos/checkpoints.ts'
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
