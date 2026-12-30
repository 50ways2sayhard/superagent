import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { clientHub } from '../support/client-hub.ts'
import { ScriptedAgent } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'
import { extractTodoItems } from '../../src/adapters/runner/agents/tool-summary.ts'
import { mergePr } from '../../src/hub/shared/git-actions.ts'
import {
  countTicketTodos,
  createTicketTodo,
  listTicketTodos,
  MAX_TICKET_TODOS,
  reconcileAgentTodos,
  toggleTicketTodo,
} from '../../src/hub/repos/todos.ts'
import { openStore } from '../../src/hub/store/db.ts'

function initGitRepo(dir: string): void {
  mkdirSync(dir, { recursive: true })
  execFileSync('git', ['init', '-b', 'feat/todos-gate'], { cwd: dir })
  execFileSync('git', ['config', 'user.email', 'test@example.com'], { cwd: dir })
  execFileSync('git', ['config', 'user.name', 'Test User'], { cwd: dir })
  writeFileSync(join(dir, 'README.md'), '# test\n')
  execFileSync('git', ['add', '.'], { cwd: dir })
  execFileSync('git', ['commit', '-m', 'init'], { cwd: dir })
}

test('ticket todo CRUD endpoints support create, list, update, toggle, delete, authz, and 50-item cap', async (t) => {
  const h = await clientHub(t)

  const asked = await h.call('/api/v1/ask', {
    text: 'build shared todos',
    requestId: 'todo-crud-1',
  })
  assert.equal(asked.status, 200)
  await h.hub.drain()
  const ticketId = h.hub.tickets()[0]?.id
  assert.ok(ticketId)

  // Empty initially
  const empty = await h.call('/api/v1/tickets/todos', { ticketId })
  assert.equal(empty.status, 200)
  assert.deepEqual(empty.body.todos, [])
  assert.equal(empty.body.openCount, 0)
  assert.equal(empty.body.totalCount, 0)

  // Create two user todos
  const c1 = await h.call('/api/v1/tickets/todos/create', {
    ticketId,
    content: 'Verify narrow mobile layout',
  })
  assert.equal(c1.status, 200)
  assert.equal(c1.body.todo.source, 'user')
  assert.equal(c1.body.todo.status, 'pending')
  assert.equal(c1.body.openCount, 1)
  assert.equal(c1.body.totalCount, 1)

  const c2 = await h.call('/api/v1/tickets/todos/create', {
    ticketId,
    content: 'Confirm production env changelog',
  })
  assert.equal(c2.status, 200)
  assert.equal(c2.body.openCount, 2)
  assert.equal(c2.body.totalCount, 2)

  // TicketView exposes openTodoCount / totalTodoCount
  const listed = await h.call('/api/v1/tickets', {})
  assert.equal(listed.status, 200)
  const summary = listed.body.tickets.find((tk: { id: string }) => tk.id === ticketId)
  assert.equal(summary.openTodoCount, 2)
  assert.equal(summary.totalTodoCount, 2)

  // Inline edit
  const updated = await h.call('/api/v1/tickets/todos/update', {
    ticketId,
    todoId: c1.body.todo.id,
    content: 'Verify narrow mobile layout regression',
  })
  assert.equal(updated.status, 200)
  assert.equal(updated.body.todo.content, 'Verify narrow mobile layout regression')

  // Toggle completed -> openCount drops to 1
  const toggled = await h.call('/api/v1/tickets/todos/toggle', {
    ticketId,
    todoId: c1.body.todo.id,
  })
  assert.equal(toggled.status, 200)
  assert.equal(toggled.body.todo.status, 'completed')
  assert.equal(toggled.body.openCount, 1)

  // Delete second item -> openCount drops to 0
  const deleted = await h.call('/api/v1/tickets/todos/delete', {
    ticketId,
    todoId: c2.body.todo.id,
  })
  assert.equal(deleted.status, 200)
  assert.equal(deleted.body.deleted, true)
  assert.equal(deleted.body.openCount, 0)
  assert.equal(deleted.body.totalCount, 1)

  // Verify transactional journal entries were recorded for all CRUD mutations (id/reason-only).
  const db = openStore(h.dbPath)
  t.after(() => db.close())
  const journalRows = db
    .prepare('SELECT kind, data FROM journal WHERE ticket_id = ?')
    .all(ticketId) as { kind: string; data: string }[]
  const kinds = new Set(journalRows.map((e) => e.kind))
  assert.ok(kinds.has('ticket.todo.created'))
  assert.ok(kinds.has('ticket.todo.updated'))
  assert.ok(kinds.has('ticket.todo.toggled'))
  assert.ok(kinds.has('ticket.todo.deleted'))
  for (const entry of journalRows.filter((e) => e.kind.startsWith('ticket.todo.'))) {
    const parsed = JSON.parse(entry.data) as Record<string, unknown>
    assert.equal('content' in parsed, false, 'journal entries must not include todo text')
  }

  // Enforce 50-item cap
  for (let i = 1; i < MAX_TICKET_TODOS; i++) {
    const r = await h.call('/api/v1/tickets/todos/create', {
      ticketId,
      content: `Item ${i}`,
    })
    assert.equal(r.status, 200)
  }
  const overCap = await h.call('/api/v1/tickets/todos/create', {
    ticketId,
    content: 'Item 51 should fail',
  })
  assert.equal(overCap.status, 400)
  assert.equal(overCap.body.code, 'TODO_LIMIT_EXCEEDED')
})

test('ticket todo authorization fails closed for non-admin, null-initiator, and readonly_debug users', async (t) => {
  const h = await clientHub(t)

  // Alice creates a ticket (initiator = alice)
  const asked = await h.call('/api/v1/ask', {
    text: 'alice private task',
    requestId: 'todo-authz-1',
  })
  assert.equal(asked.status, 200)
  await h.hub.drain()
  const aliceTicketId = h.hub.tickets()[0]?.id
  assert.ok(aliceTicketId)

  // Bob (non-admin) cannot read or mutate Alice's ticket todos
  const bobRead = await h.call('/api/v1/tickets/todos', { ticketId: aliceTicketId }, h.tokens.bob)
  assert.equal(bobRead.status, 403)
  const bobCreate = await h.call(
    '/api/v1/tickets/todos/create',
    { ticketId: aliceTicketId, content: 'unauthorized' },
    h.tokens.bob,
  )
  assert.equal(bobCreate.status, 403)

  // Clear initiator (simulates system/Cron/GitHub ticket with null/empty initiator)
  const db = openStore(h.dbPath)
  t.after(() => db.close())
  db.prepare(`UPDATE ticket SET placement = '{}' WHERE id = ?`).run(aliceTicketId)

  // Non-admin Bob must still be denied (fail closed!) on both read and write
  const bobReadNull = await h.call(
    '/api/v1/tickets/todos',
    { ticketId: aliceTicketId },
    h.tokens.bob,
  )
  assert.equal(bobReadNull.status, 403)
  const bobCreateNull = await h.call(
    '/api/v1/tickets/todos/create',
    { ticketId: aliceTicketId, content: 'unauthorized on system ticket' },
    h.tokens.bob,
  )
  assert.equal(bobCreateNull.status, 403)

  // Admin Alice can read and write system ticket todos
  const adminCreate = await h.call(
    '/api/v1/tickets/todos/create',
    { ticketId: aliceTicketId, content: 'admin item' },
    h.tokens.alice,
  )
  assert.equal(adminCreate.status, 200)
  const todoId = adminCreate.body.todo.id as string

  // readonly_debug user can read tickets/todos, but cannot write/update/toggle/delete
  const debugToken = h.hub.users.add('debugger', { scope: 'readonly_debug' })
  const debugRead = await h.call('/api/v1/tickets/todos', { ticketId: aliceTicketId }, debugToken)
  assert.equal(debugRead.status, 200)
  assert.equal(debugRead.body.todos.length, 1)

  for (const [route, payload] of [
    ['/api/v1/tickets/todos/create', { ticketId: aliceTicketId, content: 'nope' }],
    ['/api/v1/tickets/todos/update', { ticketId: aliceTicketId, todoId, content: 'nope' }],
    ['/api/v1/tickets/todos/toggle', { ticketId: aliceTicketId, todoId }],
    ['/api/v1/tickets/todos/delete', { ticketId: aliceTicketId, todoId }],
  ] as const) {
    const res = await h.call(route, payload, debugToken)
    assert.equal(res.status, 403, `readonly_debug must be blocked from ${route}`)
  }
})

test('reconcileAgentTodos preserves existing items beyond 50 and caps only new insertions', () => {
  const db = openStore(':memory:')
  const ticketId = 'T-reconcile-over-50'

  // Seed 50 existing agent items
  const initialSnapshot = Array.from({ length: MAX_TICKET_TODOS }, (_, i) => ({
    content: `Agent task ${i}`,
    status: 'pending' as const,
  }))
  const first = reconcileAgentTodos(db, ticketId, initialSnapshot, 1000)
  assert.equal(first.items.length, MAX_TICKET_TODOS)

  // Now send a 55-item snapshot where 5 NEW items appear first, pushing existing items 45..49
  // past index 50. Existing items must NOT be silently deleted, and updates to them must apply!
  const nextSnapshot = [
    ...Array.from({ length: 5 }, (_, i) => ({
      content: `Brand new overflow task ${i}`,
      status: 'pending' as const,
    })),
    ...Array.from({ length: MAX_TICKET_TODOS }, (_, i) => ({
      content: `Agent task ${i}`,
      status: i === 49 ? ('completed' as const) : ('pending' as const),
    })),
  ]
  const second = reconcileAgentTodos(db, ticketId, nextSnapshot, 2000)
  assert.equal(second.items.length, MAX_TICKET_TODOS)
  const byContent = new Map(second.items.map((item) => [item.content, item]))
  // Existing item #49 (at index 54 in incoming) must still exist AND be marked completed!
  assert.equal(byContent.get('Agent task 49')?.status, 'completed')
  // All 50 original items are preserved; new insertions were capped at 50 total.
  for (let i = 0; i < MAX_TICKET_TODOS; i++) {
    assert.ok(byContent.has(`Agent task ${i}`), `Agent task ${i} must not be deleted`)
  }
  assert.equal(byContent.has('Brand new overflow task 0'), false)
})

test('agent TodoWrite and todo_list reconciliation preserves user items and manual user checkoffs', () => {
  const db = openStore(':memory:')
  const ticketId = 'T-reconcile'

  // User creates two items and manually checks one off
  const u1 = createTicketTodo(db, {
    ticketId,
    content: 'Verify narrow mobile layout',
    source: 'user',
    now: 1000,
  })
  assert.equal(u1.ok, true)
  const u2 = createTicketTodo(db, {
    ticketId,
    content: 'Confirm prod env vars',
    source: 'user',
    now: 1001,
  })
  assert.equal(u2.ok, true)
  if (!u2.ok) throw new Error('expected ok')
  toggleTicketTodo(db, { ticketId, todoId: u2.todo.id, completed: true, now: 1002 })

  // Agent emits Claude TodoWrite snapshot
  const claudeTodos = extractTodoItems('TodoWrite', {
    todos: [
      { content: 'Add auth unit tests', status: 'in_progress', activeForm: 'Writing auth tests' },
      { content: 'Update route error mapping', status: 'pending' },
    ],
  })
  assert.ok(claudeTodos)
  const first = reconcileAgentTodos(db, ticketId, claudeTodos, 2000)
  assert.equal(first.changed, true)
  assert.equal(first.items.length, 4)

  // User manually checks off one of the agent's items
  const agentItem = first.items.find((i) => i.content === 'Add auth unit tests')
  assert.ok(agentItem)
  assert.equal(agentItem.source, 'agent')
  toggleTicketTodo(db, { ticketId, todoId: agentItem.id, completed: true, now: 2100 })

  // Agent emits Codex todo_list snapshot that still lists "Add auth unit tests" as not completed
  // and marks "Update route error mapping" completed
  const codexTodos = extractTodoItems('todo_list', {
    items: [
      { text: 'Add auth unit tests', completed: false },
      { text: 'Update route error mapping', completed: true },
      { text: 'Confirm prod env vars', completed: false },
    ],
  })
  assert.ok(codexTodos)
  const second = reconcileAgentTodos(db, ticketId, codexTodos, 3000)
  const byContent = new Map(second.items.map((i) => [i.content, i]))

  // User's manual checkoff on agent item is preserved!
  assert.equal(byContent.get('Add auth unit tests')?.status, 'completed')
  // Agent's completion of its own item is applied!
  assert.equal(byContent.get('Update route error mapping')?.status, 'completed')
  // User's manual checkoff on user item is preserved!
  assert.equal(byContent.get('Confirm prod env vars')?.status, 'completed')
  // User-created item not in agent snapshot is preserved!
  assert.equal(byContent.get('Verify narrow mobile layout')?.source, 'user')
  assert.equal(byContent.get('Verify narrow mobile layout')?.status, 'pending')

  const counts = countTicketTodos(db, ticketId)
  assert.equal(counts.open, 1)
  assert.equal(counts.total, 4)
  assert.equal(listTicketTodos(db, ticketId).length, 4)
})

test('mergePr and fs/pr-merge return 409 UNFINISHED_TODOS when open todos remain and succeed once cleared', async (t) => {
  const repoDir = join(tempDir('todos-gate-'), 'repo')
  initGitRepo(repoDir)

  // Unit test on mergePr directly
  const blockedUnit = await mergePr({
    path: repoDir,
    allowHostPaths: true,
    checkUnfinishedTodos: () => ({ openCount: 2, ticketId: 'T-1' }),
    exec: async () => {
      throw new Error('gh pr merge must not be invoked when open todos remain')
    },
  })
  assert.ok('error' in blockedUnit)
  assert.equal(blockedUnit.status, 409)
  assert.equal(blockedUnit.code, 'UNFINISHED_TODOS')

  // Allowed when openCount is 0
  let ghCalled = false
  const allowedUnit = await mergePr({
    path: repoDir,
    allowHostPaths: true,
    checkUnfinishedTodos: () => null,
    exec: async (cmd, _cwd, args) => {
      if (cmd === 'gh' && args[0] === 'pr' && args[1] === 'merge') {
        ghCalled = true
        return { exitCode: 0, stdout: 'Merged PR #42', stderr: '', timedOut: false, enoent: false }
      }
      return { exitCode: 0, stdout: repoDir, stderr: '', timedOut: false, enoent: false }
    },
  })
  assert.ok(!('error' in allowedUnit))
  assert.equal(allowedUnit.merged, true)
  assert.equal(ghCalled, true)

  // End-to-end HTTP test via fs/pr-merge: multi-ticket same-repo isolation + explicit ticketId + worktree matching
  const worktreeA = join(tempDir('todos-gate-wt-a-'), 'wt-a')
  const worktreeB = join(tempDir('todos-gate-wt-b-'), 'wt-b')
  const otherRepo = join(tempDir('todos-gate-other-'), 'other')
  initGitRepo(worktreeA)
  initGitRepo(worktreeB)
  initGitRepo(otherRepo)

  const h = await clientHub(t, {
    agent: new ScriptedAgent(() => [
      { type: 'text', text: 'PR ready' },
      { type: 'report', status: 'waiting', summary: 'PR ready for review', question: 'Merge?' },
    ]),
    overrides: {
      projects: [{ id: 'proj_gate', name: 'gate-repo', kind: 'local', path: repoDir }],
    },
  })
  const askedA = await h.call('/api/v1/ask', {
    text: '@gate-repo ship PR #42',
    scope: 'gate-repo',
    requestId: 'todo-gate-a',
  })
  assert.equal(askedA.status, 200)
  const askedB = await h.call('/api/v1/ask', {
    text: '@gate-repo ship PR #43',
    scope: 'gate-repo',
    requestId: 'todo-gate-b',
  })
  assert.equal(askedB.status, 200)
  await h.hub.drain()
  const tickets = h.hub.tickets()
  assert.equal(tickets.length, 2)
  const ticketA = tickets[0]!.id
  const ticketB = tickets[1]!.id

  // Bind each ticket to its own actual worktree via checkpoint.workspace_dir
  const db = openStore(h.dbPath)
  t.after(() => db.close())
  db.prepare(
    `INSERT INTO checkpoint (id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, created_at)
     VALUES (?, ?, ?, 'refs/checkpoints/a', 'abc123', 'tree123', ?, 'turn', 1, ?)`,
  ).run('cp-a', ticketA, 'asgn-a', worktreeA, Date.now())
  db.prepare(
    `INSERT INTO checkpoint (id, ticket_id, assignment_id, ref, commit_sha, tree_sha, workspace_dir, kind, files_changed, created_at)
     VALUES (?, ?, ?, 'refs/checkpoints/b', 'def456', 'tree456', ?, 'turn', 1, ?)`,
  ).run('cp-b', ticketB, 'asgn-b', worktreeB, Date.now())

  // Add an open todo ONLY on ticketA
  const created = await h.call('/api/v1/tickets/todos/create', {
    ticketId: ticketA,
    content: 'Finish final review check',
  })
  assert.equal(created.status, 200)

  // 1. Direct call with explicit ticketA on worktreeA -> 409 UNFINISHED_TODOS
  const blockedWithTicketA = await h.call('/api/v1/fs/pr-merge', {
    path: worktreeA,
    ticketId: ticketA,
    prNumber: 42,
  })
  assert.equal(blockedWithTicketA.status, 409)
  assert.equal(blockedWithTicketA.body.code, 'UNFINISHED_TODOS')

  // 2. Direct call WITHOUT ticketId on worktreeA (matched strictly by checkpoint.workspace_dir) -> 409
  const blockedByWorktreeA = await h.call('/api/v1/fs/pr-merge', {
    path: worktreeA,
    prNumber: 42,
  })
  assert.equal(blockedByWorktreeA.status, 409)
  assert.equal(blockedByWorktreeA.body.code, 'UNFINISHED_TODOS')

  // 3. Multi-ticket isolation: ticketB (same repo, 0 open todos) MUST NOT be blocked by ticketA!
  const allowedTicketB = await h.call('/api/v1/fs/pr-merge', {
    path: worktreeB,
    ticketId: ticketB,
    prNumber: 43,
  })
  assert.notEqual(allowedTicketB.status, 409)
  assert.notEqual(allowedTicketB.body?.code, 'UNFINISHED_TODOS')

  // 4. Merging in worktreeB WITHOUT ticketId MUST NOT be blocked by ticketA
  const allowedWorktreeB = await h.call('/api/v1/fs/pr-merge', {
    path: worktreeB,
    prNumber: 43,
  })
  assert.notEqual(allowedWorktreeB.status, 409)
  assert.notEqual(allowedWorktreeB.body?.code, 'UNFINISHED_TODOS')

  // 5. Merging in shared project repoDir WITHOUT ticketId MUST NOT aggregate worktreeA's todos
  const allowedSharedRepo = await h.call('/api/v1/fs/pr-merge', {
    path: repoDir,
    prNumber: 44,
  })
  assert.notEqual(allowedSharedRepo.status, 409)
  assert.notEqual(allowedSharedRepo.body?.code, 'UNFINISHED_TODOS')

  // 6. Explicit ticketA against an unrelated repo MUST NOT block
  const allowedOtherRepo = await h.call('/api/v1/fs/pr-merge', {
    path: otherRepo,
    ticketId: ticketA,
    prNumber: 45,
  })
  assert.notEqual(allowedOtherRepo.status, 409)
  assert.notEqual(allowedOtherRepo.body?.code, 'UNFINISHED_TODOS')

  // 7. Ended/archived explicit ticketA with open todos MUST NOT block
  db.prepare(`UPDATE ticket SET ended = ? WHERE id = ?`).run(Date.now(), ticketA)
  const allowedEndedTicketA = await h.call('/api/v1/fs/pr-merge', {
    path: worktreeA,
    ticketId: ticketA,
    prNumber: 42,
  })
  assert.notEqual(allowedEndedTicketA.status, 409)
  assert.notEqual(allowedEndedTicketA.body?.code, 'UNFINISHED_TODOS')

  // Re-open ticketA, then check off the last todo -> no longer blocked by UNFINISHED_TODOS
  db.prepare(`UPDATE ticket SET ended = NULL WHERE id = ?`).run(ticketA)
  const toggled = await h.call('/api/v1/tickets/todos/toggle', {
    ticketId: ticketA,
    todoId: created.body.todo.id,
    completed: true,
  })
  assert.equal(toggled.status, 200)
  assert.equal(toggled.body.openCount, 0)

  const afterClear = await h.call('/api/v1/fs/pr-merge', {
    path: worktreeA,
    ticketId: ticketA,
    prNumber: 42,
  })
  assert.notEqual(afterClear.status, 409)
  assert.notEqual(afterClear.body?.code, 'UNFINISHED_TODOS')
})
