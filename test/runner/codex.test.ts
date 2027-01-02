import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { CodexAdapter } from '../../src/adapters/runner/agents/codex.ts'
import { fakeCli, reportBlock } from '../support/fake-cli.ts'
import { collect, ctx, skill } from '../support/adapter-harness.ts'
import { tempDir } from '../support/tmp.ts'

const ready = reportBlock({
  status: 'ready',
  summary: 'Fixed',
  pr: 'https://github.com/acme/app/pull/9',
})
const thread = { type: 'thread.started', thread_id: '0199-thread' }
const usage = {
  type: 'turn.completed',
  usage: {
    input_tokens: 100,
    cached_input_tokens: 10,
    output_tokens: 20,
    reasoning_output_tokens: 5,
  },
}
const said = (text: string) => ({
  type: 'item.completed',
  item: { id: 'i9', type: 'agent_message', text },
})

test('codex JSONL is normalized into session, text, tools, usage, report and turn_end', async () => {
  const { bin } = fakeCli([
    {
      stdout: [
        thread,
        { type: 'turn.started' },
        {
          type: 'item.started',
          item: {
            id: 'i1',
            type: 'command_execution',
            command: 'npm test',
            aggregated_output: '',
            exit_code: null,
            status: 'in_progress',
          },
        },
        {
          type: 'item.completed',
          item: {
            id: 'i1',
            type: 'command_execution',
            command: 'npm test',
            aggregated_output: 'ok',
            exit_code: 0,
            status: 'completed',
          },
        },
        {
          type: 'item.completed',
          item: {
            id: 'i2',
            type: 'file_change',
            changes: [{ path: 'src/a.ts', kind: 'update' }],
            status: 'completed',
          },
        },
        {
          type: 'item.completed',
          item: {
            id: 'i3',
            type: 'mcp_tool_call',
            server: 'superagent',
            tool: 'report',
            arguments: {},
            result: null,
            error: null,
            status: 'completed',
          },
        },
        { type: 'item.completed', item: { id: 'i4', type: 'reasoning', text: 'thinking' } },
        said(`Done.\n\n${ready}`),
        usage,
      ],
    },
  ])

  const events = await collect(new CodexAdapter({ bin }), ctx())

  assert.deepEqual(events, [
    { type: 'session', ref: '0199-thread' },
    { type: 'tool', name: 'shell', callId: 'i1', target: 'npm test' },
    {
      type: 'tool_result',
      callId: 'i1',
      name: 'shell',
      target: 'npm test',
      ok: true,
      output: 'ok',
    },
    { type: 'tool', name: 'edit', callId: 'i2', target: 'src/a.ts' },
    {
      type: 'tool_result',
      callId: 'i2',
      name: 'edit',
      target: 'src/a.ts',
      ok: true,
      output: 'update src/a.ts',
    },
    { type: 'tool', name: 'superagent.report', callId: 'i3' },
    { type: 'tool_result', callId: 'i3', name: 'superagent.report', ok: true },
    { type: 'thinking', text: 'thinking' },
    { type: 'text', text: `Done.\n\n${ready}` },
    { type: 'usage', inputTokens: 100, outputTokens: 25, cumulative: true },
    { type: 'report', status: 'ready', summary: 'Fixed', pr: 'https://github.com/acme/app/pull/9' },
    { type: 'turn_end' },
  ])
})

test('a new run works in the assignment dir with a danger-full-access sandbox; a resume reuses the thread from that dir', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
  ])
  const adapter = new CodexAdapter({ bin, model: 'gpt-5.5' })
  const fresh = ctx()

  await collect(adapter, fresh)
  await collect(
    adapter,
    ctx({ dir: fresh.dir, resumeRef: '0199-thread', prompt: 'Also add a test' }),
  )

  const [first, second] = calls()
  assert.deepEqual(first.argv.slice(0, 2), ['exec', '--json'])
  for (const f of ['--skip-git-repo-check', '-C', '-s', '-m']) assert.ok(first.argv.includes(f), f)
  assert.equal(first.argv[first.argv.indexOf('-s') + 1], 'danger-full-access')
  assert.match(first.argv.at(-1)!, /superagent-report/)
  assert.match(first.argv.at(-1)!, /Fix the parser/)

  assert.deepEqual(second.argv.slice(0, 3), ['exec', 'resume', '--json'])
  assert.ok(!second.argv.includes('-C') && !second.argv.includes('-s'))
  assert.deepEqual(second.argv.slice(-2, -1), ['0199-thread'])
  assert.match(second.argv.at(-1)!, /Also add a test/)
  assert.equal(second.cwd.replace(/^\/private/, ''), fresh.dir.replace(/^\/private/, ''))
})

test('a usage-limit failure is a quota error; other failures are plain errors', async () => {
  const quota = fakeCli([
    {
      stdout: [
        thread,
        {
          type: 'turn.failed',
          error: { message: 'You’ve hit your usage limit. Try again later.' },
        },
      ],
      exitCode: 1,
    },
  ])
  const broken = fakeCli([
    { stdout: [{ type: 'error', message: 'stream disconnected' }], exitCode: 1 },
  ])

  const a = (await collect(new CodexAdapter({ bin: quota.bin }), ctx())).find(
    (e) => e.type === 'error',
  )
  const b = (await collect(new CodexAdapter({ bin: broken.bin }), ctx())).find(
    (e) => e.type === 'error',
  )

  assert.deepEqual(a, {
    type: 'error',
    message: 'You’ve hit your usage limit. Try again later.',
    kind: 'quota',
  })
  assert.deepEqual(b, { type: 'error', message: 'stream disconnected' })
})

test('an unreadable report is rewritten in the same thread', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [thread, said('All done.'), usage] },
    { stdout: [thread, said(ready), usage] },
  ])

  const events = await collect(new CodexAdapter({ bin }), ctx())

  assert.equal(events.filter((e) => e.type === 'report').length, 1)
  const repair = calls()[1].argv
  assert.deepEqual(repair.slice(0, 2), ['exec', 'resume'])
  assert.ok(repair.includes('0199-thread'))
  assert.match(repair.at(-1)!, /do not redo/i)
})

test('skills go into the repo-scope .agents/skills folder and are excluded via .git/info/exclude without touching .gitignore', async () => {
  const { bin } = fakeCli([
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
  ])
  const c = ctx({ skills: [skill('acme-ops/code-style', 'Use tabs.')] })
  execFileSync('git', ['init'], { cwd: c.dir, stdio: 'ignore' })
  const excludeFile = join(c.dir, '.git', 'info', 'exclude')
  writeFileSync(excludeFile, '# existing exclude\n*.local\n')

  await collect(new CodexAdapter({ bin }), c)
  await collect(new CodexAdapter({ bin }), c)

  assert.match(
    readFileSync(join(c.dir, '.agents', 'skills', 'acme-ops-code-style', 'SKILL.md'), 'utf8'),
    /Use tabs\./,
  )
  assert.ok(!existsSync(join(c.dir, '.agents', 'skills', '.gitignore')))
  assert.ok(!existsSync(join(c.dir, '.gitignore')))
  assert.ok(!existsSync(join(c.dir, 'AGENTS.md')))

  const excludeText = readFileSync(excludeFile, 'utf8')
  assert.match(excludeText, /# existing exclude/)
  assert.match(excludeText, /\*\.local/)
  const matches = excludeText
    .split(/\r?\n/)
    .filter((l) => l.trim() === '/.agents/skills/acme-ops-code-style/')
  assert.equal(matches.length, 1)
  assert.equal(
    execFileSync('git', ['status', '--porcelain'], { cwd: c.dir, encoding: 'utf8' }).trim(),
    '',
  )
})

test('skills staging skips .git/info/exclude in non-git dirs and resolves commondir in git worktrees', async () => {
  const { bin } = fakeCli([
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
  ])

  // Non-git directory: never creates .gitignore or .git.
  const nonGit = ctx({ skills: [skill('acme-ops/code-style', 'Use tabs.')] })
  await collect(new CodexAdapter({ bin }), nonGit)
  assert.match(
    readFileSync(join(nonGit.dir, '.agents', 'skills', 'acme-ops-code-style', 'SKILL.md'), 'utf8'),
    /Use tabs\./,
  )
  assert.ok(!existsSync(join(nonGit.dir, '.agents', 'skills', '.gitignore')))
  assert.ok(!existsSync(join(nonGit.dir, '.git')))

  // Git worktree layout: `.git` file -> gitdir -> commondir -> <commonDir>/info/exclude.
  const base = mkdtempSync(join(tmpdir(), 'sa-codex-wt-'))
  const commonGitDir = join(base, 'repo', '.git')
  const wtGitDir = join(commonGitDir, 'worktrees', 'wt1')
  const wtDir = join(base, 'wt1')
  mkdirSync(join(commonGitDir, 'info'), { recursive: true })
  mkdirSync(wtGitDir, { recursive: true })
  mkdirSync(wtDir, { recursive: true })
  writeFileSync(join(wtGitDir, 'commondir'), '../..\n')
  writeFileSync(join(wtDir, '.git'), `gitdir: ${wtGitDir}\n`)

  await collect(
    new CodexAdapter({ bin }),
    ctx({ dir: wtDir, skills: [skill('acme-ops/code-style', 'Use tabs.')] }),
  )
  assert.ok(!existsSync(join(wtDir, '.agents', 'skills', '.gitignore')))
  assert.match(
    readFileSync(join(commonGitDir, 'info', 'exclude'), 'utf8'),
    /\/\.agents\/skills\/acme-ops-code-style\//,
  )
})

test('probe reads the codex version', async () => {
  const { bin } = fakeCli([], 'codex-cli 0.160.1')

  assert.deepEqual(await new CodexAdapter({ bin }).probe({ PATH: process.env.PATH }), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unknown',
  })
})

function fakeAuthCodex(authBody: string): string {
  const dir = tempDir('sa-codex-auth-')
  const bin = join(dir, 'codex')
  writeFileSync(
    bin,
    `#!/usr/bin/env node
if (process.argv.includes('--version')) {
  process.stdout.write('codex-cli 0.160.1\\n')
  process.exit(0)
}
if (process.argv[2] === 'login' && process.argv[3] === 'status') {
  ${authBody}
} else {
  process.exit(1)
}
`,
  )
  chmodSync(bin, 0o755)
  return bin
}

test('probe parses Codex login status across API keys, JSON, ANSI, malformed JSON, plain text, unknown subcommands, and timeouts', async () => {
  const baseEnv = { PATH: process.env.PATH }

  // API key fast paths skip CLI login status probe.
  const failingAuthBin = fakeAuthCodex('process.exit(1)')
  assert.deepEqual(
    await new CodexAdapter({ bin: failingAuthBin }).probe({
      ...baseEnv,
      OPENAI_API_KEY: 'sk-openai-test',
    }),
    { ok: true, version: '0.160.1', authStatus: 'authenticated', authDetail: 'OPENAI_API_KEY set' },
  )
  assert.deepEqual(
    await new CodexAdapter({ bin: failingAuthBin }).probe({
      ...baseEnv,
      CODEX_API_KEY: 'sk-codex-test',
    }),
    { ok: true, version: '0.160.1', authStatus: 'authenticated', authDetail: 'CODEX_API_KEY set' },
  )

  // JSON loggedIn and authenticated fields (with ANSI escapes and loggedIn precedence).
  const jsonLoggedIn = fakeAuthCodex(
    `process.stdout.write('\\x1b[32m{"loggedIn":true}\\x1b[0m\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: jsonLoggedIn }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'authenticated',
    authDetail: 'CLI session active',
  })

  const jsonAuthenticated = fakeAuthCodex(
    `process.stdout.write(JSON.stringify({ authenticated: true }) + '\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: jsonAuthenticated }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'authenticated',
    authDetail: 'CLI session active',
  })

  const jsonLoggedInTakesPrecedence = fakeAuthCodex(
    `process.stdout.write(JSON.stringify({ loggedIn: false, authenticated: true }) + '\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: jsonLoggedInTakesPrecedence }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unauthenticated',
    authDetail: 'not logged in (run `codex login`)',
  })

  const jsonAuthenticatedFalse = fakeAuthCodex(
    `process.stdout.write(JSON.stringify({ authenticated: false }) + '\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: jsonAuthenticatedFalse }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unauthenticated',
    authDetail: 'not logged in (run `codex login`)',
  })

  // Malformed JSON starting with `{` falls through to plain-text parsing.
  const malformedUnauthed = fakeAuthCodex(
    `process.stdout.write('{broken json: login required\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: malformedUnauthed }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unauthenticated',
    authDetail: 'not logged in (run `codex login`)',
  })

  const malformedAuthed = fakeAuthCodex(
    `process.stdout.write('{broken json: authenticated\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: malformedAuthed }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'authenticated',
    authDetail: 'CLI session active',
  })

  // Unknown subcommand returns unknown.
  const unknownCmd = fakeAuthCodex(
    `process.stderr.write("error: unrecognized subcommand 'status'\\n"); process.exit(1)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: unknownCmd }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unknown',
  })

  // Plain-text ANSI output: unauthenticated, authenticated when ok, unknown when non-zero exit.
  const plainUnauthed = fakeAuthCodex(
    `process.stderr.write('\\x1b[31mNot logged in\\x1b[0m\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: plainUnauthed }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unauthenticated',
    authDetail: 'not logged in (run `codex login`)',
  })

  const plainAuthedOk = fakeAuthCodex(
    `process.stdout.write('\\x1b[32mLogged in using ChatGPT\\x1b[0m\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: plainAuthedOk }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'authenticated',
    authDetail: 'CLI session active',
  })

  const plainAuthedNonZero = fakeAuthCodex(
    `process.stdout.write('Logged in using ChatGPT\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new CodexAdapter({ bin: plainAuthedNonZero }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unknown',
  })

  // Timeout reports unknown with adapter-specific timeout detail.
  const slowBin = fakeAuthCodex(`setTimeout(() => process.exit(0), 5000)`)
  class FastTimeoutCodexAdapter extends CodexAdapter {
    protected override execProbe(args: string[], env: NodeJS.ProcessEnv) {
      return super.execProbe(args, env, 50)
    }
  }
  assert.deepEqual(await new FastTimeoutCodexAdapter({ bin: slowBin }).probe(baseEnv), {
    ok: true,
    version: '0.160.1',
    authStatus: 'unknown',
    authDetail: 'login status check timed out',
  })
})

test('a review run gets a read-only sandbox, also when its report is rewritten', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [thread, said('no report here'), usage] },
    { stdout: [thread, said(ready), usage] },
  ])

  await collect(new CodexAdapter({ bin }), ctx({ role: 'review' }))

  const [first, repair] = calls()
  assert.equal(first.argv[first.argv.indexOf('-s') + 1], 'read-only')
  assert.ok(repair.argv.includes('sandbox_mode="read-only"'), repair.argv.join(' '))
})

test('passes model_reasoning_effort override when effort is configured and maps off to none', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
  ])

  await collect(new CodexAdapter({ bin, effort: 'xhigh' }), ctx())
  await collect(new CodexAdapter({ bin, effort: 'off' }), ctx())
  await collect(new CodexAdapter({ bin }), ctx())

  const [withXhigh, withOff, without] = calls()
  assert.ok(withXhigh.argv.includes('model_reasoning_effort="xhigh"'), withXhigh.argv.join(' '))
  assert.ok(withOff.argv.includes('model_reasoning_effort="none"'), withOff.argv.join(' '))
  assert.ok(!without.argv.some((a) => a.includes('model_reasoning_effort')))
})

test('codex captures failing command exit detail, multi-file change summary, todo_list, reasoning text, and honors redactVerbose', async () => {
  const runScript = {
    stdout: [
      thread,
      { type: 'item.started', item: { id: 'r1', type: 'reasoning', text: '' } },
      {
        type: 'item.completed',
        item: { id: 'r1', type: 'reasoning', text: 'HIDDEN_CODEX_REASONING' },
      },
      {
        type: 'item.completed',
        item: {
          id: 'td1',
          type: 'todo_list',
          items: [
            { text: 'Build', completed: true },
            { text: 'Fix error', completed: false },
          ],
        },
      },
      {
        type: 'item.started',
        item: {
          id: 'c1',
          type: 'command_execution',
          command: 'npm run build',
          status: 'in_progress',
        },
      },
      {
        type: 'item.completed',
        item: {
          id: 'c1',
          type: 'command_execution',
          command: 'npm run build',
          exit_code: 2,
          aggregated_output: 'FAIL: ts error',
          status: 'failed',
        },
      },
      {
        type: 'item.completed',
        item: {
          id: 'f1',
          type: 'file_change',
          changes: [{ path: 'a.ts' }, { path: 'b.ts' }, { path: 'c.ts' }, { path: 'd.ts' }],
          status: 'completed',
        },
      },
      said(ready),
      usage,
    ],
  }
  const { bin } = fakeCli([runScript, runScript])

  const events = await collect(new CodexAdapter({ bin }), ctx())
  const thinkingEvents = events.filter((e) => e.type === 'thinking')
  assert.equal(thinkingEvents.length, 2)
  assert.equal(thinkingEvents[0].text, undefined)
  assert.equal(thinkingEvents[1].text, 'HIDDEN_CODEX_REASONING')
  assert.deepEqual(
    events.filter((e) => e.type === 'todo'),
    [
      {
        type: 'todo',
        todos: [
          { content: 'Build', status: 'completed' },
          { content: 'Fix error', status: 'pending' },
        ],
      },
    ],
  )
  assert.deepEqual(
    events.filter((e) => e.type === 'tool' || e.type === 'tool_result'),
    [
      { type: 'tool', name: 'shell', callId: 'c1', target: 'npm run build' },
      {
        type: 'tool_result',
        callId: 'c1',
        name: 'shell',
        target: 'npm run build',
        ok: false,
        detail: 'exit 2: FAIL: ts error',
        output: 'FAIL: ts error',
      },
      { type: 'tool', name: 'edit', callId: 'f1', target: 'a.ts, b.ts, c.ts +1' },
      {
        type: 'tool_result',
        callId: 'f1',
        name: 'edit',
        target: 'a.ts, b.ts, c.ts +1',
        ok: true,
        output: 'change a.ts\nchange b.ts\nchange c.ts\nchange d.ts',
      },
    ],
  )

  const redacted = await collect(new CodexAdapter({ bin }), ctx({ redactVerbose: true }))
  assert.equal(JSON.stringify(redacted).includes('HIDDEN_CODEX_REASONING'), false)
  assert.equal(redacted.filter((e) => e.type === 'thinking').length, 1)
  assert.equal(
    redacted.some((e) => e.type === 'tool_result' && Boolean(e.output)),
    false,
  )
})

test('codex unwraps /bin/zsh -lc shell commands and emits inputSummary unless redactVerbose is set', async () => {
  const innerCmd =
    'git status\nnpm test -- --reporter=spec\n' + 'echo check-step; '.repeat(12).trim()
  const wrappedCmd = `/bin/zsh -lc '${innerCmd}'`
  const runScript = {
    stdout: [
      thread,
      {
        type: 'item.started',
        item: { id: 'cmd1', type: 'command_execution', command: wrappedCmd, status: 'in_progress' },
      },
      {
        type: 'item.completed',
        item: {
          id: 'cmd1',
          type: 'command_execution',
          command: wrappedCmd,
          exit_code: 0,
          aggregated_output: 'all green',
          status: 'completed',
        },
      },
      said(ready),
      usage,
    ],
  }
  const { bin } = fakeCli([runScript, runScript])

  const events = await collect(new CodexAdapter({ bin }), ctx())
  const toolEv = events.find((e) => e.type === 'tool')
  const resultEv = events.find((e) => e.type === 'tool_result')
  assert.equal(toolEv?.type === 'tool' && toolEv.target?.startsWith('git status npm test'), true)
  assert.equal(toolEv?.type === 'tool' && toolEv.target?.includes('/bin/zsh -lc'), false)
  assert.equal(toolEv?.type === 'tool' && toolEv.inputSummary, innerCmd)
  assert.equal(
    resultEv?.type === 'tool_result' && resultEv.target?.startsWith('git status npm test'),
    true,
  )
  assert.equal(resultEv?.type === 'tool_result' && resultEv.inputSummary, innerCmd)

  const redacted = await collect(new CodexAdapter({ bin }), ctx({ redactVerbose: true }))
  assert.equal(
    redacted.some(
      (e) => (e.type === 'tool' || e.type === 'tool_result') && Boolean(e.inputSummary),
    ),
    false,
  )
})

test('uses configured sandboxPolicy on new and resume turns while read-only context always overrides it', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
  ])
  const wsAdapter = new CodexAdapter({ bin, sandboxPolicy: 'workspace-write' })
  const fresh = ctx()
  await collect(wsAdapter, fresh)
  await collect(wsAdapter, ctx({ dir: fresh.dir, resumeRef: '0199-thread', prompt: 'Follow up' }))

  const dangerAdapter = new CodexAdapter({
    bin,
    sandboxPolicy: 'danger-full-access',
    extraArgs: ['-s', 'danger-full-access'],
  })
  await collect(dangerAdapter, ctx({ role: 'review' }))
  await collect(
    dangerAdapter,
    ctx({ role: 'review', dir: fresh.dir, resumeRef: '0199-thread', prompt: 'Re-review' }),
  )

  const [wsNew, wsResume, reviewNew, reviewResume] = calls()
  assert.equal(wsNew.argv[wsNew.argv.indexOf('-s') + 1], 'workspace-write')
  assert.ok(wsResume.argv.includes('sandbox_mode="workspace-write"'), wsResume.argv.join(' '))

  assert.equal(reviewNew.argv.filter((a) => a === '-s').length, 1)
  assert.equal(reviewNew.argv[reviewNew.argv.indexOf('-s') + 1], 'read-only')
  assert.equal(reviewNew.argv.includes('danger-full-access'), false)
  assert.ok(reviewResume.argv.includes('sandbox_mode="read-only"'), reviewResume.argv.join(' '))
  assert.equal(reviewResume.argv.includes('danger-full-access'), false)
})

test('per-assignment sandboxPolicy and effort override profile defaults on new and resume turns', async () => {
  const { bin, calls } = fakeCli([
    { stdout: [thread, said(ready), usage] },
    { stdout: [thread, said(ready), usage] },
  ])
  const adapter = new CodexAdapter({
    bin,
    sandboxPolicy: 'danger-full-access',
    effort: 'low',
    extraArgs: ['-s', 'danger-full-access'],
  })

  const first = ctx({ sandboxPolicy: 'workspace-write', effort: 'high' })
  await collect(adapter, first)
  await collect(
    adapter,
    ctx({
      dir: first.dir,
      resumeRef: '0199-thread',
      prompt: 'Read-only check',
      sandboxPolicy: 'read-only',
      effort: 'off',
    }),
  )

  const [run1, run2] = calls()
  assert.equal(run1.argv.filter((a) => a === '-s').length, 1)
  assert.equal(run1.argv[run1.argv.indexOf('-s') + 1], 'workspace-write')
  assert.ok(run1.argv.includes('model_reasoning_effort="high"'), run1.argv.join(' '))
  assert.equal(run1.argv.includes('danger-full-access'), false)

  assert.ok(run2.argv.includes('sandbox_mode="read-only"'), run2.argv.join(' '))
  assert.ok(run2.argv.includes('model_reasoning_effort="none"'), run2.argv.join(' '))
  assert.equal(run2.argv.includes('danger-full-access'), false)
})
