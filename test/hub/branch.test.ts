import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import type { AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import { parseSlashCommand } from '../../src/hub/shared/mentions.ts'
import { ScriptedAgent } from '../support/fakes.ts'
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

test('parseSlashCommand parses /branch with and without optional name', () => {
  assert.deepEqual(parseSlashCommand('/branch'), {
    command: 'branch',
    body: '',
  })
  assert.deepEqual(parseSlashCommand('/branch alt-approach'), {
    command: 'branch',
    body: 'alt-approach',
  })
  assert.deepEqual(parseSlashCommand('/plan investigate auth'), {
    command: 'plan',
    body: 'investigate auth',
  })
  assert.equal(parseSlashCommand('/unknown foo'), null)
})

test('ClaudeCodeAdapter emits --resume <ref> --fork-session in fork mode', () => {
  const adapter = new ClaudeCodeAdapter() as any
  const args: string[] = adapter.args(
    {
      id: 'A-1',
      ticketId: 'T-1',
      dir: '/tmp/work',
      contextFile: '/tmp/work/context.json',
      prompt: 'Try alternative design',
      role: 'work',
    },
    'Try alternative design',
    'sess-parent-123',
    'fork',
  )
  assert.ok(args.includes('--resume'))
  assert.ok(args.includes('sess-parent-123'))
  assert.ok(args.includes('--fork-session'))
  const resumeIdx = args.indexOf('--resume')
  assert.equal(args[resumeIdx + 1], 'sess-parent-123')
})

test('tickets/branch clones history and isolated worktree at checkpoint or latest without mutating parent', async (t) => {
  const repo = initRepo('sa-hub-branch-')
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

  // Turn 1 on parent ticket.
  const askRes = await h.call('/api/v1/ask', {
    text: '@demo first turn change',
    requestId: 'req-branch-1',
  })
  assert.equal(askRes.status, 200)
  let parentId = ''
  const deadline = Date.now() + 5000
  while (!parentId && Date.now() < deadline) {
    const list = await h.call('/api/v1/tickets', {})
    const first = (list.body.tickets as { id: string }[])[0]
    if (first) parentId = first.id
    else await new Promise((r) => setTimeout(r, 20))
  }
  assert.ok(parentId)
  await waitForTicketPhase(h.call, parentId, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  const parentWorkDir = agent.starts[0].dir
  assert.equal(readFileSync(join(parentWorkDir, 'app.txt'), 'utf8'), 'turn-1\n')

  // Turn 2 on parent ticket.
  const replyRes = await h.call('/api/v1/reply', {
    ticketId: parentId,
    text: 'second turn change',
    requestId: 'req-branch-2',
  })
  assert.equal(replyRes.status, 200)
  await waitForTicketPhase(h.call, parentId, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()
  assert.equal(readFileSync(join(parentWorkDir, 'app.txt'), 'utf8'), 'turn-2\n')
  assert.equal(existsSync(join(parentWorkDir, 'turn-2.txt')), true)

  // List checkpoints on parent -> newest first (cp2 before turn 2, cp1 before turn 1).
  const cpList = await h.call('/api/v1/tickets/checkpoints', { ticketId: parentId }, h.tokens.alice)
  assert.equal(cpList.status, 200)
  assert.equal(cpList.body.checkpoints.length, 2)
  const cpBeforeTurn2 = cpList.body.checkpoints[0]
  assert.ok(cpBeforeTurn2?.id)

  // Authz: non-initiator non-admin cannot branch.
  const denied = await h.call(
    '/api/v1/tickets/branch',
    { ticketId: parentId, name: 'unauthorized' },
    carolToken,
  )
  assert.equal(denied.status, 403)

  // Branch from checkpoint before turn 2 with an initial prompt.
  const cpBranchRes = await h.call(
    '/api/v1/tickets/branch',
    {
      ticketId: parentId,
      checkpointId: cpBeforeTurn2.id,
      name: 'alt-from-cp2',
      prompt: 'explore alternative approach',
    },
    h.tokens.alice,
  )
  assert.equal(cpBranchRes.status, 200)
  assert.equal(cpBranchRes.body.ok, true)
  assert.equal(cpBranchRes.body.parentTicketId, parentId)
  assert.equal(cpBranchRes.body.branchedFromCheckpointId, cpBeforeTurn2.id)
  const childFromCp = cpBranchRes.body.ticket
  assert.ok(childFromCp?.id)
  assert.notEqual(childFromCp.id, parentId)
  assert.equal(childFromCp.parentTicketId, parentId)
  assert.equal(childFromCp.branchedFromCheckpointId, cpBeforeTurn2.id)
  assert.equal(childFromCp.shortName, 'alt-from-cp2')

  await waitForTicketPhase(h.call, childFromCp.id, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  // Child ran in a separate worktree and received seeded branch history context.
  const childStart = agent.starts[2]
  assert.ok(childStart)
  assert.notEqual(childStart.dir, parentWorkDir)
  const childContextText = readFileSync(childStart.contextFile, 'utf8')
  assert.ok(
    childContextText.includes('branch_history') && childContextText.includes('first turn change'),
    'expected child first assignment contextFile to include cloned branch history context',
  )
  assert.equal(
    childContextText.includes('second turn change'),
    false,
    'expected child branched at cpBeforeTurn2 to exclude post-checkpoint turn 2 input',
  )
  // Checkpoint before turn 2 had turn-1.txt but NOT turn-2.txt.
  assert.equal(existsSync(join(childStart.dir, 'turn-1.txt')), true)
  assert.equal(existsSync(join(childStart.dir, 'turn-2.txt')), false)
  // Parent worktree was completely untouched!
  assert.equal(readFileSync(join(parentWorkDir, 'app.txt'), 'utf8'), 'turn-2\n')
  assert.equal(existsSync(join(parentWorkDir, 'turn-2.txt')), true)
  assert.equal(existsSync(join(parentWorkDir, 'turn-3.txt')), false)

  // Branch from latest state (no checkpointId) with uncommitted file in parent.
  writeFileSync(join(parentWorkDir, 'uncommitted.txt'), 'draft-state\n')
  const latestBranchRes = await h.call(
    '/api/v1/tickets/branch',
    {
      ticketId: parentId,
      name: 'latest-copy',
      prompt: 'continue from latest',
    },
    h.tokens.alice,
  )
  assert.equal(latestBranchRes.status, 200)
  const latestChild = latestBranchRes.body.ticket
  assert.equal(latestChild.parentTicketId, parentId)
  assert.equal(latestChild.branchedFromCheckpointId, undefined)

  await waitForTicketPhase(h.call, latestChild.id, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  const latestStart = agent.starts[3]
  assert.ok(latestStart)
  assert.notEqual(latestStart.dir, parentWorkDir)
  assert.equal(readFileSync(join(latestStart.dir, 'uncommitted.txt'), 'utf8'), 'draft-state\n')
  assert.equal(existsSync(join(latestStart.dir, 'turn-2.txt')), true)
  // Parent still intact with its draft file.
  assert.equal(readFileSync(join(parentWorkDir, 'uncommitted.txt'), 'utf8'), 'draft-state\n')
})

test('tickets/branch rejects running ticket with 409 conflict and succeeds after stopping', async (t) => {
  const repo = initRepo('sa-hub-branch-busy-')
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
  const askRes = await h.call('/api/v1/ask', {
    text: '@demo long running task',
    requestId: 'req-branch-busy',
  })
  assert.equal(askRes.status, 200)

  let ticketId = ''
  const deadline = Date.now() + 5000
  while (!ticketId && Date.now() < deadline) {
    const list = await h.call('/api/v1/tickets', {})
    const first = (list.body.tickets as { id: string; phase: string }[])[0]
    if (first && first.phase === 'working') ticketId = first.id
    else await new Promise((r) => setTimeout(r, 20))
  }
  assert.ok(ticketId)

  // Branching while running returns 409 TICKET_RUNNING.
  const busyRes = await h.call('/api/v1/tickets/branch', { ticketId }, h.tokens.alice)
  assert.equal(busyRes.status, 409)
  assert.equal(busyRes.body.code, 'TICKET_RUNNING')

  // Stop the ticket, then branching succeeds.
  const stopRes = await h.call('/api/v1/stop', { ticketId }, h.tokens.alice)
  assert.equal(stopRes.status, 200)
  releaseTurn()
  await waitForTicketPhase(h.call, ticketId, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  const okRes = await h.call(
    '/api/v1/tickets/branch',
    { ticketId, name: 'after-stop' },
    h.tokens.alice,
  )
  assert.equal(okRes.status, 200)
  assert.equal(okRes.body.ok, true)
  assert.equal(okRes.body.parentTicketId, ticketId)
})
