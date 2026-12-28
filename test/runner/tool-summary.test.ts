import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { ActivityItem } from '../../src/protocol/assignment.ts'
import type {
  AgentAdapter,
  AgentEvent,
  AssignmentContext,
  SessionHandle,
} from '../../src/adapters/runner/agents/adapter.ts'
import {
  extractTodoItems,
  extractToolErrorDetail,
  extractToolInputSummary,
  extractToolOutputPreview,
  extractToolTarget,
  formatTodoTargetSummary,
  sanitizeActivityText,
  sanitizeMultilineActivityText,
  summarizeFileChanges,
  unwrapShellCommand,
} from '../../src/adapters/runner/agents/tool-summary.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { tempDir } from '../support/tmp.ts'

test('sanitizeActivityText redacts secrets and relativizes workspace paths including macOS /private prefix', () => {
  const workDir = '/Users/alice/work/proj-a'
  assert.equal(
    sanitizeActivityText(
      'curl -H "Authorization: Bearer secret-tok-123456" https://alice:hunter2@git.example.com/org/repo',
      workDir,
    ),
    'curl -H "Authorization: Bearer [REDACTED]" https://[REDACTED]@git.example.com/org/repo',
  )
  assert.equal(
    sanitizeActivityText(
      'API_KEY="sk-live-abcdef" GITHUB_TOKEN=ghp_12345 PASSWORD=pass cat /private/Users/alice/work/proj-a/src/hub/plans.ts',
      workDir,
    ),
    'API_KEY=[REDACTED] GITHUB_TOKEN=[REDACTED] PASSWORD=[REDACTED] cat src/hub/plans.ts',
  )
  assert.equal(
    sanitizeActivityText(`${workDir}/clients/gui/lib/app.dart`, workDir),
    'clients/gui/lib/app.dart',
  )
})

test('extractToolTarget, summarizeFileChanges, and extractToolErrorDetail handle common shapes concisely', () => {
  assert.equal(extractToolTarget('Read', { file_path: 'src/hub/store.ts' }), 'src/hub/store.ts')
  assert.equal(extractToolTarget('Bash', { command: 'npm\nrun  test' }), 'npm run test')
  assert.equal(
    extractToolTarget('Grep', { pattern: 'inspectTask', path: 'src/hub' }),
    'inspectTask in src/hub',
  )
  assert.equal(extractToolTarget('WebSearch', { query: 'flutter test' }), 'flutter test')
  assert.equal(
    summarizeFileChanges([{ path: 'a.ts' }, { path: 'b.ts' }, { path: 'c.ts' }, { path: 'd.ts' }]),
    'a.ts, b.ts, c.ts +1',
  )
  assert.equal(
    extractToolErrorDetail([{ type: 'text', text: 'failed line 1\n  line 2' }]),
    'failed line 1 line 2',
  )
})

test('sanitizeMultilineActivityText, todo extraction, input summary, and output preview handle verbose fields safely', () => {
  const workDir = '/Users/alice/work/proj-a'
  const lines = Array.from(
    { length: 10 },
    (_, i) => `line ${i + 1} TOKEN=s${i} ${workDir}/src/f${i}.ts`,
  ).join('\n')
  const head = sanitizeMultilineActivityText(lines, workDir, {
    maxLines: 4,
    maxLen: 2000,
    retain: 'head',
  })
  assert.match(head, /^line 1 TOKEN=\[REDACTED\] src\/f0\.ts/)
  assert.match(head, /…（已省略后 6 行）$/)

  const tail = sanitizeMultilineActivityText(lines, workDir, {
    maxLines: 4,
    maxLen: 2000,
    retain: 'tail',
  })
  assert.match(tail, /^…（已省略前 6 行）/)
  assert.match(tail, /line 10 TOKEN=\[REDACTED\] src\/f9\.ts$/)

  const claudeTodos = extractTodoItems('TodoWrite', {
    todos: [
      { content: 'Read files', status: 'completed' },
      { content: 'Edit handler', status: 'in_progress' },
    ],
  })
  assert.deepEqual(claudeTodos, [
    { content: 'Read files', status: 'completed' },
    { content: 'Edit handler', status: 'in_progress' },
  ])
  assert.equal(formatTodoTargetSummary(claudeTodos!), '1/2 · Edit handler')

  const codexTodos = extractTodoItems('todo_list', {
    items: [
      { text: 'Build', completed: true },
      { text: 'Test', completed: false },
    ],
  })
  assert.deepEqual(codexTodos, [
    { content: 'Build', status: 'completed' },
    { content: 'Test', status: 'pending' },
  ])

  const editSummary = extractToolInputSummary('Edit', {
    old_string: 'const a = 1',
    new_string: 'const a = 2',
  })
  assert.equal(editSummary, '-1 / +1 行\n- const a = 1\n+ const a = 2')
  const writeSummary = extractToolInputSummary('Write', { content: 'a\nb\nc' })
  assert.equal(writeSummary, '写入 3 行')

  assert.equal(extractToolOutputPreview('Read', 'a\nb\nc'), '已读取 3 行')
  assert.equal(extractToolOutputPreview('Bash', 'ok line 1\nok line 2'), 'ok line 1\nok line 2')
})

test('Runner emits sanitized verbose fields with actor=worker and strips them when redactVerbose is true', async () => {
  const workRoot = tempDir('sa-runner-rich-')
  let startedDir = ''
  const agent: AgentAdapter = {
    kind: 'claude_code',
    async start(c: AssignmentContext): Promise<SessionHandle> {
      startedDir = c.dir
      return { ref: 's-1', ctx: c }
    },
    async *events(h: SessionHandle): AsyncIterable<AgentEvent> {
      const c = h.ctx as AssignmentContext
      yield { type: 'thinking', text: `Check API_KEY=sk-123 in ${c.dir}/src/main.ts` }
      yield { type: 'todo', todos: [{ content: 'Fix bug', status: 'in_progress' }] }
      yield {
        type: 'tool',
        name: 'Edit',
        callId: 'c1',
        target: `${c.dir}/src/main.ts`,
        inputSummary: `- const k = "old"\n+ const k = "new"`,
      }
      yield {
        type: 'tool_result',
        callId: 'c1',
        name: 'Edit',
        ok: true,
        durationMs: 120,
        output: 'updated 1 file',
      }
      yield {
        type: 'tool',
        name: 'Bash',
        callId: 'c2',
        target: 'TOKEN=abc123 curl https://u:p@host/x',
      }
      yield {
        type: 'tool_result',
        callId: 'c2',
        name: 'Bash',
        ok: false,
        detail: `error in ${c.dir}/fail.ts`,
        output: `stack 1\nerror in ${c.dir}/fail.ts`,
      }
      yield { type: 'report', status: 'ready', summary: 'done' }
      yield { type: 'turn_end' }
    },
    async cancel() {},
  }

  const runWith = async (redactVerbose?: boolean) => {
    const activities: ActivityItem[] = []
    const runner = new Runner({ agent, workRoot })
    let endedResolve!: () => void
    const endedPromise = new Promise<void>((r) => {
      endedResolve = r
    })
    runner.attach({
      started() {},
      accepted() {},
      report() {},
      activity(_aid, item) {
        activities.push(item)
      },
      ended() {
        endedResolve()
      },
    })
    runner.launch({
      assignmentId: redactVerbose ? 'A-rich-redact' : 'A-rich-1',
      ticketId: redactVerbose ? 'T-rich-redact' : 'T-rich-1',
      shortName: redactVerbose ? 't-rich-redact' : 't-rich-1',
      prompt: 'check files',
      context: [],
      ...(redactVerbose ? { redactVerbose: true } : {}),
    })
    await endedPromise
    await runner.close()
    return activities
  }

  const activities = await runWith(false)
  assert.ok(startedDir)
  assert.equal(activities.length, 6)
  assert.deepEqual(activities[0], {
    kind: 'thinking',
    text: '正在思考…',
    meta: {
      status: 'running',
      actor: 'worker',
      thinkingText: 'Check API_KEY=[REDACTED] in src/main.ts',
    },
  })
  assert.deepEqual(activities[1], {
    kind: 'todo',
    text: '0/1 · Fix bug',
    meta: {
      actor: 'worker',
      target: '0/1 · Fix bug',
      todos: [{ content: 'Fix bug', status: 'in_progress' }],
    },
  })
  assert.deepEqual(activities[2], {
    kind: 'tool',
    text: 'Edit',
    meta: {
      callId: 'c1',
      tool: 'Edit',
      target: 'src/main.ts',
      status: 'running',
      actor: 'worker',
      inputSummary: '- const k = "old"\n+ const k = "new"',
    },
  })
  assert.deepEqual(activities[3], {
    kind: 'tool',
    text: 'Edit',
    meta: {
      callId: 'c1',
      tool: 'Edit',
      target: 'src/main.ts',
      status: 'ok',
      durationMs: 120,
      actor: 'worker',
      output: 'updated 1 file',
    },
  })
  assert.deepEqual(activities[4], {
    kind: 'tool',
    text: 'Bash',
    meta: {
      callId: 'c2',
      tool: 'Bash',
      target: 'TOKEN=[REDACTED] curl https://[REDACTED]@host/x',
      status: 'running',
      actor: 'worker',
    },
  })
  assert.equal(activities[5].kind, 'tool')
  assert.equal(activities[5].meta?.status, 'error')
  assert.equal(activities[5].meta?.detail, 'error in fail.ts')
  assert.equal(activities[5].meta?.output, 'stack 1\nerror in fail.ts')
  assert.equal(activities[5].meta?.actor, 'worker')
  assert.equal(typeof activities[5].meta?.durationMs, 'number')

  const redacted = await runWith(true)
  assert.equal(redacted[0].meta?.thinkingText, undefined)
  assert.equal(redacted[2].meta?.inputSummary, undefined)
  assert.equal(redacted[3].meta?.output, undefined)
  assert.equal(redacted[5].meta?.output, undefined)
})

test('unwrapShellCommand, expanded extractToolTarget shapes, and long shell/spawn/steer input summaries', () => {
  assert.equal(unwrapShellCommand("/bin/zsh -lc 'git status'"), 'git status')
  assert.equal(unwrapShellCommand('/bin/bash -lc "ls -la \'foo\'"'), "ls -la 'foo'")
  const complex = `/bin/zsh -lc 'echo "a" && printf '"'"'%s\\n'"'"' b'`
  assert.equal(unwrapShellCommand(complex), complex)

  assert.equal(
    extractToolTarget('shell', { command: "/bin/zsh -lc 'npm test\nnpm run lint'" }),
    'npm test npm run lint',
  )
  assert.equal(
    extractToolTarget('read', { path: 'src/a.ts', offset: 10, limit: 50 }),
    'src/a.ts (L10+50)',
  )
  assert.equal(extractToolTarget('read', { path: 'src/a.ts', offset: 10 }), 'src/a.ts (L10)')
  assert.equal(extractToolTarget('read', { path: 'src/a.ts', limit: 80 }), 'src/a.ts (80行)')
  assert.equal(
    extractToolTarget('spawn', { capability: 'coding', prompt: 'Fix the parser bug' }),
    'coding · Fix the parser bug',
  )
  assert.equal(
    extractToolTarget('steer', { assignmentId: 'A-12', text: 'Use strict mode' }),
    'A-12 · Use strict mode',
  )
  assert.equal(extractToolTarget('read_plan', { planId: 7 }), 'plan #7')
  assert.equal(extractToolTarget('read_report', { reportId: 42 }), 'report #42')
  assert.equal(extractToolTarget('save_memory', { key: 'env.ftp' }), 'env.ftp')

  const longCmd = `echo start\n${'x'.repeat(2200)}\necho end`
  const wrappedLong = `/bin/zsh -lc '${longCmd}'`
  const shellSummary = extractToolInputSummary('shell', { command: wrappedLong })
  assert.equal(shellSummary, longCmd)

  const overCap = `echo a\n${'y'.repeat(4200)}`
  assert.equal(extractToolInputSummary('bash', { command: overCap })?.length, 4000)

  const shortCmd = `/bin/zsh -lc 'git status'`
  assert.equal(extractToolInputSummary('shell', { command: shortCmd }), undefined)

  const spawnPrompt = 'line 1\nline 2\nline 3'
  assert.equal(
    extractToolInputSummary('spawn', { capability: 'coding', prompt: spawnPrompt }),
    spawnPrompt,
  )
  const steerText = 'detail line 1\ndetail line 2'
  assert.equal(
    extractToolInputSummary('steer', { assignmentId: 'A-1', text: steerText }),
    steerText,
  )
})
