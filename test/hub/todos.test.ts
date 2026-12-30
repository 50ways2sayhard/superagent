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

  // End-to-end HTTP test via fs/pr-merge with explicit ticketId and via project repoRoot match
  const h = await clientHub(t, {
    agent: new ScriptedAgent(() => [
      { type: 'text', text: 'PR #42 ready' },
      { type: 'report', status: 'waiting', summary: 'PR #42 ready for review', question: 'Merge?' },
    ]),
    overrides: {
      projects: [{ id: 'proj_gate', name: 'gate-repo', kind: 'local', path: repoDir }],
    },
  })
  const asked = await h.call('/api/v1/ask', {
    text: '@gate-repo ship PR #42',
    scope: 'gate-repo',
    requestId: 'todo-gate-1',
  })
  assert.equal(asked.status, 200)
  await h.hub.drain()
  const ticketId = h.hub.tickets()[0]?.id
  assert.ok(ticketId)

  const created = await h.call('/api/v1/tickets/todos/create', {
    ticketId,
    content: 'Finish final review check',
  })
  assert.equal(created.status, 200)

  // Direct call to fs/pr-merge with explicit ticketId -> 409 UNFINISHED_TODOS
  const blockedWithTicket = await h.call('/api/v1/fs/pr-merge', {
    path: repoDir,
    ticketId,
    prNumber: 42,
  })
  assert.equal(blockedWithTicket.status, 409)
  assert.equal(blockedWithTicket.body.code, 'UNFINISHED_TODOS')

  // Direct call to fs/pr-merge WITHOUT ticketId (matched via project repoRoot) -> 409 UNFINISHED_TODOS
  const blockedByRepo = await h.call('/api/v1/fs/pr-merge', {
    path: repoDir,
    prNumber: 42,
  })
  assert.equal(blockedByRepo.status, 409)
  assert.equal(blockedByRepo.body.code, 'UNFINISHED_TODOS')

  // Check off the last todo -> no longer blocked by UNFINISHED_TODOS (reaches gh CLI)
  const toggled = await h.call('/api/v1/tickets/todos/toggle', {
    ticketId,
    todoId: created.body.todo.id,
    completed: true,
  })
  assert.equal(toggled.status, 200)
  assert.equal(toggled.body.openCount, 0)

  const afterClear = await h.call('/api/v1/fs/pr-merge', {
    path: repoDir,
    ticketId,
    prNumber: 42,
  })
  assert.notEqual(afterClear.status, 409)
  assert.notEqual(afterClear.body?.code, 'UNFINISHED_TODOS')
})
