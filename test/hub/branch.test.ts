import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import type { AgentEvent } from '../../src/adapters/runner/agents/adapter.ts'
import {
  cleanupTicketWorktree,
  prepareBranchedWorkspace,
} from '../../src/adapters/runner/worktree.ts'
import type { ProjectConfig } from '../../src/config/defaults.ts'
import { branchTicket, BRANCH_SEED_KEY_PREFIX } from '../../src/hub/engine/branch.ts'
import { roleEngine } from '../../src/hub/orchestration/roles.ts'
import {
  insertConversationEntry,
  listTicketConversationRows,
} from '../../src/hub/repos/conversations.ts'
import { getStateJson } from '../../src/hub/repos/kv.ts'
import { getTicketPlacementRaw, insertTicket } from '../../src/hub/repos/tickets.ts'
import { openStore } from '../../src/hub/store/db.ts'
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

test('branchTicket emits ticket change event, sanitizes conversation cards, strips plan placement, and seeds Role context', async (t) => {
  const repo = initRepo('sa-hub-branch-role-')
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repo }]
  const agent = new ScriptedAgent(() => [
    { type: 'report', status: 'ready', summary: 'Parent work completed' },
  ])
  const h = await clientHub(t, {
    agent,
    overrides: {
      projects,
    },
  })
  const db = openStore(h.dbPath)
  t.after(() => db.close())

  // Seed a parent ticket that belongs to a Plan step + Role and has interactive cards in conversation.
  const parentId = 'T-plan-role-parent'
  const now = Date.now()
  insertTicket(db, {
    id: parentId,
    shortName: 'plan-role-parent',
    mandate: { triggerId: 'trig-1', planId: 42, planStepId: 7 },
    channel: { source: 'gui', thread: 'main' },
    placement: {
      capability: 'coder',
      dataClass: 'public',
      initiator: 'alice',
      source: 'gui',
      role: 'coder',
      mode: 'plan',
      planId: 42,
      planStepId: 7,
      project: 'demo',
    },
    createdAt: now - 1000,
  })
  // Plain conversation turn with cross-ticket references that must be stripped.
  insertConversationEntry(
    db,
    {
      speaker: 'person',
      author: 'alice',
      ticketId: parentId,
      to: parentId,
      text: 'Implement feature X',
      triggerId: 'trig-1',
      planId: 42,
      originMeta: { ticketId: parentId, planId: 42 },
    } as any,
    now - 900,
  )
  // Interactive card-only row (no text) must be skipped.
  insertConversationEntry(
    db,
    {
      speaker: 'role',
      role: 'coder',
      ticketId: parentId,
      to: parentId,
      questionCard: { questionId: 'Q-parent-1', title: 'Pick option' },
      planCard: { planId: 42, title: 'Plan 42' },
    } as any,
    now - 800,
  )
  // Non-progress report on parent ticket.
  db.prepare(
    'INSERT INTO report (ticket_id, assignment_id, status, data, at) VALUES (?, ?, ?, ?, ?)',
  ).run(
    parentId,
    'A-parent-1',
    'ready',
    JSON.stringify({ summary: 'Drafted initial approach for X' }),
    now - 700,
  )

  const changeEvents: { kind: string; ticketId?: string }[] = []
  const ctx = {
    db,
    now: () => Date.now(),
    settings: {
      defaultClass: 'coder',
      placement: { dataClasses: { levels: ['public'] } },
    },
    roles: [
      {
        name: 'coder',
        prompt: 'You are a coder.',
        model: 'fake/model',
        workers: ['worker'],
        collaboration: 'solo',
      },
    ],
    projects,
    executor: {
      profiles: [],
    },
    notifyChange: (ev: { kind: string; ticketId?: string }) => {
      changeEvents.push(ev)
    },
  }

  const res = await branchTicket(ctx as any, {
    ticketId: parentId,
    name: 'role-branch',
    by: { login: 'alice', admin: true },
  })
  assert.equal(res.ok, true)
  if (!res.ok) return

  // Issue 1: notifyChange must emit kind: 'ticket' with childTicketId so clients refresh.
  assert.ok(
    changeEvents.some((ev) => ev.kind === 'ticket' && ev.ticketId === res.ticketId),
    `expected { kind: 'ticket', ticketId: '${res.ticketId}' }, got ${JSON.stringify(changeEvents)}`,
  )

  // Issue 3a: placement strips planId, planStepId, and mode: 'plan'.
  const childPlacement = getTicketPlacementRaw<Record<string, unknown>>(db, res.ticketId)
  assert.ok(childPlacement)
  assert.equal(childPlacement.planId, undefined)
  assert.equal(childPlacement.planStepId, undefined)
  assert.equal(childPlacement.mode, undefined)
  assert.equal(childPlacement.parentTicketId, parentId)
  assert.equal(childPlacement.role, 'coder')

  // Issue 4: cloned conversation rows strip interactive cards & cross-ticket references.
  const childConvs = listTicketConversationRows(db, res.ticketId)
  assert.equal(childConvs.length, 1)
  assert.equal(childConvs[0].body.text, 'Implement feature X')
  assert.equal(childConvs[0].body.ticketId, res.ticketId)
  assert.equal(childConvs[0].body.triggerId, undefined)
  assert.equal(childConvs[0].body.planId, undefined)
  assert.equal(childConvs[0].body.originMeta, undefined)
  assert.equal(childConvs[0].body.questionCard, undefined)
  assert.equal(childConvs[0].body.planCard, undefined)

  // Issue 3b: Role ticketContext surfaces parentTicketId and cloned branch_history reports.
  const engine = roleEngine(ctx as any)
  const roleCtx = engine.ticketContext(res.ticketId)
  assert.ok(!('error' in roleCtx))
  if ('error' in roleCtx) return
  assert.equal(roleCtx.parentTicketId, parentId)
  assert.ok(
    roleCtx.inputs.some(
      (item) =>
        item.source === 'branch_history' && item.text.includes('Drafted initial approach for X'),
    ),
    'expected Role ticketContext.inputs to include cloned branch_history report',
  )
})

test('branchTicket cleans up forced-worktree child directory for isolation:direct parent on commit failure or thrown error', async (t) => {
  const repo = initRepo('sa-hub-branch-direct-cleanup-')
  const workRoot = tempDir('sa-work-direct-cleanup-')
  const projects: ProjectConfig[] = [
    { name: 'demo', kind: 'local', path: repo, isolation: 'direct' },
  ]
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const h = await clientHub(t, { agent, overrides: { projects } })
  const db = openStore(h.dbPath)
  t.after(() => db.close())

  const parentId = 'T-direct-parent'
  insertTicket(db, {
    id: parentId,
    shortName: 'direct-parent',
    mandate: {},
    channel: { source: 'gui', thread: 'main' },
    placement: {
      capability: 'coder',
      dataClass: 'public',
      initiator: 'alice',
      source: 'gui',
      project: 'demo',
      workspace: { kind: 'local', name: 'demo', path: repo, isolation: 'direct' },
    },
    createdAt: Date.now() - 1000,
  })

  let createdDir = ''
  const cleanupCalls: { shortName: string; isolation?: string }[] = []
  const ctx = {
    db,
    now: () => Date.now(),
    settings: {
      defaultClass: 'coder',
      placement: { dataClasses: { levels: ['public'] } },
    },
    roles: [],
    projects,
    executor: {
      async branchWorkspace(args: {
        parentShortName: string
        childShortName: string
        workspace?: any
      }) {
        const res = await prepareBranchedWorkspace({
          workRoot,
          parentShortName: args.parentShortName,
          childShortName: args.childShortName,
          workspace: args.workspace,
        })
        if (res.ok) createdDir = res.workspaceDir
        // Simulate a concurrent assignment starting on parent before commit tx runs,
        // forcing commitRes.ok === false (409 TICKET_RUNNING).
        db.prepare(
          "INSERT INTO assignment (id, ticket_id, role, status, prompt, context, attempt, accepted, created_at) VALUES (?, ?, 'work', 'running', 'p', '[]', 1, 0, ?)",
        ).run('A-race-1', parentId, Date.now())
        return res
      },
      async cleanupWorkspace(args: { shortName: string; workspace?: any }) {
        cleanupCalls.push({
          shortName: args.shortName,
          isolation: args.workspace?.isolation,
        })
        await cleanupTicketWorktree({
          workRoot,
          shortName: args.shortName,
          workspace: args.workspace,
        })
      },
    },
  }

  const res = await branchTicket(ctx as any, {
    ticketId: parentId,
    name: 'race-branch',
    by: { login: 'alice', admin: true },
  })
  assert.equal(res.ok, false)
  if (!res.ok) assert.equal(res.status, 409)
  assert.equal(cleanupCalls.length, 1)
  assert.equal(cleanupCalls[0].isolation, 'worktree')
  assert.ok(createdDir, 'expected child worktree to have been created before commit check')
  assert.equal(existsSync(createdDir), false, 'expected child worktree directory to be cleaned up')

  // Also test thrown error inside commit tx (e.g., DB/runtime error during commit).
  db.prepare("DELETE FROM assignment WHERE id = 'A-race-1'").run()
  createdDir = ''
  cleanupCalls.length = 0
  ctx.now = () => {
    throw new Error('simulated commit tx failure')
  }
  ctx.executor.branchWorkspace = async (args: {
    parentShortName: string
    childShortName: string
    workspace?: any
  }) => {
    const prep = await prepareBranchedWorkspace({
      workRoot,
      parentShortName: args.parentShortName,
      childShortName: args.childShortName,
      workspace: args.workspace,
    })
    if (prep.ok) createdDir = prep.workspaceDir
    return prep
  }

  await assert.rejects(
    () =>
      branchTicket(ctx as any, {
        ticketId: parentId,
        name: 'collide-branch',
        by: { login: 'alice', admin: true },
      }),
    /simulated commit tx failure/,
  )
  assert.equal(cleanupCalls.length, 1)
  assert.equal(cleanupCalls[0].isolation, 'worktree')
  assert.ok(createdDir)
  assert.equal(existsSync(createdDir), false, 'expected child worktree to be cleaned up on throw')
})

test('branchSeed survives pre-accept failure on retry and is deleted only after accepted = 1', async (t) => {
  const repo = initRepo('sa-hub-branch-seed-retry-')
  const projects: ProjectConfig[] = [{ name: 'demo', kind: 'local', path: repo }]
  let childAttempts = 0
  const agent = new ScriptedAgent((ctx) => {
    if (ctx.ticketId === parentId) {
      return [{ type: 'report', status: 'ready', summary: 'Parent turn 1 done' }]
    }
    childAttempts++
    if (childAttempts === 1) {
      // Fail BEFORE accepting (only synthesized error event, no text/report/tool events).
      return [{ type: 'error', kind: 'transient', message: 'transient 502 before accept' }]
    }
    return [{ type: 'report', status: 'ready', summary: 'Child retry succeeded' }]
  })

  const h = await clientHub(t, {
    agent,
    overrides: {
      projects,
      timing: { retryBaseMs: 20, retryMaxMs: 50 },
    },
  })

  let parentId = ''
  const askRes = await h.call('/api/v1/ask', {
    text: '@demo parent initial ask',
    requestId: 'req-seed-retry-1',
  })
  assert.equal(askRes.status, 200)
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

  const branchRes = await h.call(
    '/api/v1/tickets/branch',
    {
      ticketId: parentId,
      name: 'retry-seed-child',
      prompt: 'try alternative on child',
    },
    h.tokens.alice,
  )
  assert.equal(branchRes.status, 200)
  const childId = branchRes.body.ticket.id as string

  // Wait for both attempt 1 (pre-accept failure) and attempt 2 (accepted retry) to complete.
  const retryDeadline = Date.now() + 5000
  while (childAttempts < 2 && Date.now() < retryDeadline) {
    await new Promise((r) => setTimeout(r, 25))
  }
  await waitForTicketPhase(h.call, childId, (p) => p !== 'working' && p !== 'working/queued')
  await h.hub.drain()

  assert.equal(childAttempts, 2)
  const childStarts = agent.starts.filter((s) => s.ticketId === childId)
  assert.equal(childStarts.length, 2)
  // Both attempt 1 and retry attempt 2 must receive the branch seed's historyContext & forkSession!
  for (const start of childStarts) {
    assert.equal(start.forkSession, true)
    assert.ok(start.resumeRef, 'expected parent session ref for fork')
    const ctxText = readFileSync(start.contextFile, 'utf8')
    assert.ok(
      ctxText.includes('Parent turn 1 done'),
      'expected branch historyContext to survive pre-accept failure on retry',
    )
  }
  // After attempt 2 was accepted, the branch seed key must be deleted.
  const db = openStore(h.dbPath)
  t.after(() => db.close())
  const seedAfterAccept = getStateJson(db, `${BRANCH_SEED_KEY_PREFIX}${childId}`)
  assert.equal(seedAfterAccept, undefined)
})
