import { test } from 'node:test'
import { spawnSync } from 'node:child_process'
import assert from 'node:assert/strict'
import { writeFileSync, chmodSync, readFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import type { AgentEvent, AssignmentContext } from '../../src/adapters/runner/agents/adapter.ts'
import { tempDir } from '../support/tmp.ts'

// A stand-in `claude` binary: records argv + cwd, then prints the given stream-json lines.
function fakeClaude(lines: object[], exitCode = 0): { bin: string; argsFile: string } {
  const dir = tempDir('sa-claude-')
  const argsFile = join(dir, 'args.json')
  const bin = join(dir, 'claude')
  const out = lines.map((l) => JSON.stringify(l)).join('\n')
  writeFileSync(
    bin,
    `#!/usr/bin/env node
require('fs').writeFileSync(${JSON.stringify(argsFile)}, JSON.stringify({ argv: process.argv.slice(2), cwd: process.cwd(), env: process.env }))
process.stdout.write(${JSON.stringify(out + '\n')})
process.exit(${exitCode})
`,
  )
  chmodSync(bin, 0o755)
  return { bin, argsFile }
}

// Like fakeClaude, but the n-th invocation prints runs[n-1] and records its argv in argsFile.n.
function fakeClaudeRuns(runs: object[][]): { bin: string; argsFile: string } {
  const dir = tempDir('sa-claude-')
  const argsFile = join(dir, 'args.json')
  const counter = join(dir, 'count')
  const bin = join(dir, 'claude')
  const outs = runs.map((lines) => lines.map((l) => JSON.stringify(l)).join('\n') + '\n')
  writeFileSync(
    bin,
    `#!/usr/bin/env node
const fs = require('fs')
const n = (fs.existsSync(${JSON.stringify(counter)}) ? Number(fs.readFileSync(${JSON.stringify(counter)}, 'utf8')) : 0) + 1
fs.writeFileSync(${JSON.stringify(counter)}, String(n))
fs.writeFileSync(${JSON.stringify(argsFile)} + '.' + n, JSON.stringify({ argv: process.argv.slice(2), cwd: process.cwd() }))
process.stdout.write(${JSON.stringify(outs)}[n - 1] ?? '')
`,
  )
  chmodSync(bin, 0o755)
  return { bin, argsFile }
}

function ctx(overrides: Partial<AssignmentContext> = {}): AssignmentContext {
  return {
    ticketId: 'T-1',
    assignmentId: 'A-1',
    shortName: 't-1',
    dir: tempDir('sa-work-'),
    prompt: 'Fix the parser',
    contextFile: '/dev/null',
    ...overrides,
  }
}

async function collect(adapter: ClaudeCodeAdapter, c: AssignmentContext): Promise<AgentEvent[]> {
  const h = await adapter.start(c)
  const events: AgentEvent[] = []
  for await (const e of adapter.events(h)) events.push(e)
  return events
}

const report =
  '```superagent-report\n{"status":"ready","summary":"Fixed it","pr":"https://github.com/acme/app/pull/456"}\n```'

test('stream-json output is normalized into session, text, tool, usage, report and turn_end', async () => {
  const { bin } = fakeClaude([
    { type: 'system', subtype: 'init', session_id: 'sess-abc' },
    {
      type: 'assistant',
      message: {
        content: [
          { type: 'text', text: 'Looking' },
          { type: 'tool_use', name: 'Bash', input: {} },
        ],
      },
    },
    { type: 'user', message: { content: [{ type: 'tool_result', content: 'ok' }] } },
    {
      type: 'result',
      subtype: 'success',
      is_error: false,
      session_id: 'sess-abc',
      result: `Done.\n\n${report}`,
      usage: { input_tokens: 100, output_tokens: 20 },
    },
  ])

  const events = await collect(new ClaudeCodeAdapter({ bin }), ctx())

  assert.deepEqual(events, [
    { type: 'session', ref: 'sess-abc' },
    { type: 'text', text: 'Looking' },
    { type: 'tool', name: 'Bash' },
    { type: 'usage', inputTokens: 100, outputTokens: 20 },
    {
      type: 'report',
      status: 'ready',
      summary: 'Fixed it',
      pr: 'https://github.com/acme/app/pull/456',
    },
    { type: 'turn_end' },
  ])
})

test("usage sums the session-cumulative modelUsage, not the last call's usage", async () => {
  // Real shape from claude 2.1.311 on a resumed run: `usage` covers only the last call
  // (6783 in), while `modelUsage` is the running session total per model.
  const { bin } = fakeClaude([
    {
      type: 'result',
      subtype: 'success',
      is_error: false,
      result: report,
      usage: { input_tokens: 6783, output_tokens: 222 },
      total_cost_usd: 0.197126,
      modelUsage: {
        'model-a': { inputTokens: 26573, outputTokens: 531, costUSD: 0.180366 },
        'model-b': { inputTokens: 942, outputTokens: 482, costUSD: 0.01676 },
      },
    },
  ])

  const events = await collect(new ClaudeCodeAdapter({ bin }), ctx())

  assert.deepEqual(
    events.find((e) => e.type === 'usage'),
    {
      type: 'usage',
      inputTokens: 27515,
      outputTokens: 1013,
      costUsd: 0.197126,
      cumulative: true,
    },
  )
})

test('without modelUsage the per-call usage is not cumulative, and a resume drops the cumulative cost', async () => {
  const result = {
    type: 'result',
    subtype: 'success',
    is_error: false,
    result: report,
    usage: { input_tokens: 10, output_tokens: 5 },
    total_cost_usd: 0.01,
  }
  const fresh = await collect(new ClaudeCodeAdapter({ bin: fakeClaude([result]).bin }), ctx())
  const resumed = await collect(
    new ClaudeCodeAdapter({ bin: fakeClaude([result]).bin }),
    ctx({ resumeRef: 'sess-x' }),
  )

  assert.deepEqual(
    fresh.find((e) => e.type === 'usage'),
    { type: 'usage', inputTokens: 10, outputTokens: 5, costUsd: 0.01 },
  )
  assert.deepEqual(
    resumed.find((e) => e.type === 'usage'),
    { type: 'usage', inputTokens: 10, outputTokens: 5 },
  )
})

test('a result with neither usage nor modelUsage emits no usage event', async () => {
  const { bin } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report, modelUsage: {} },
  ])

  const events = await collect(new ClaudeCodeAdapter({ bin }), ctx())

  assert.ok(!events.some((e) => e.type === 'usage'))
})

test('runs headless in the assignment dir, and resumes the previous session when given one', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  const c = ctx({ resumeRef: 'sess-prev', prompt: 'Please also add a test' })

  await collect(new ClaudeCodeAdapter({ bin }), c)

  const { argv, cwd } = JSON.parse(readFileSync(argsFile, 'utf8'))
  assert.equal(cwd.replace(/^\/private/, ''), c.dir.replace(/^\/private/, ''))
  assert.deepEqual(argv.slice(0, 2), ['-p', 'Please also add a test'])
  assert.ok(argv.includes('stream-json'))
  assert.equal(argv[argv.indexOf('--resume') + 1], 'sess-prev')
  assert.ok(argv.includes('--append-system-prompt'))
  assert.match(
    argv[argv.indexOf('--append-system-prompt') + 1],
    /Only the superagent-report block is delivered to the human/,
  )
})

test('an unreadable report is fixed by asking the same session to rewrite only its final message', async () => {
  const { bin, argsFile } = fakeClaudeRuns([
    [{ type: 'result', subtype: 'success', is_error: false, result: 'All done, PR is up.' }],
    [{ type: 'result', subtype: 'success', is_error: false, result: report }],
  ])
  const adapter = new ClaudeCodeAdapter({ bin })
  const h = await adapter.start(ctx())
  const events: AgentEvent[] = []
  for await (const e of adapter.events(h)) events.push(e)

  assert.deepEqual(
    events.filter((e) => e.type === 'report'),
    [
      {
        type: 'report',
        status: 'ready',
        summary: 'Fixed it',
        pr: 'https://github.com/acme/app/pull/456',
      },
    ],
  )
  const second = JSON.parse(readFileSync(argsFile + '.2', 'utf8')).argv
  assert.equal(second[second.indexOf('--resume') + 1], h.ref)
  assert.match(second[1], /do not redo/i)
})

test("after two failed rewrites the turn is reported as blocked with the agent's last words", async () => {
  const noBlock = [
    { type: 'result', subtype: 'success', is_error: false, result: 'Hmm, not sure.' },
  ]
  const { bin } = fakeClaudeRuns([noBlock, noBlock, noBlock, noBlock])

  const events = await collect(new ClaudeCodeAdapter({ bin }), ctx())

  const reports = events.filter((e) => e.type === 'report')
  assert.equal(reports.length, 1)
  assert.equal(reports[0].type === 'report' && reports[0].status, 'blocked')
  assert.match(String(reports[0].type === 'report' && reports[0].summary), /Hmm, not sure\./)
})

test('a failing claude process surfaces an error', async () => {
  const { bin } = fakeClaude(
    [{ type: 'result', subtype: 'error_during_execution', is_error: true, result: 'boom' }],
    1,
  )

  const events = await collect(new ClaudeCodeAdapter({ bin }), ctx())

  assert.ok(events.some((e) => e.type === 'error'))
  assert.ok(!events.some((e) => e.type === 'report'))
})

test('a new session gets its id up front so a crash before init can still be resumed or retried cleanly', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  const adapter = new ClaudeCodeAdapter({ bin })

  const h = await adapter.start(ctx())
  for await (const _ of adapter.events(h)) {
    /* drain */
  }

  const { argv } = JSON.parse(readFileSync(argsFile, 'utf8'))
  assert.match(h.ref, /^[0-9a-f-]{36}$/)
  assert.equal(argv[argv.indexOf('--session-id') + 1], h.ref)
  assert.ok(!argv.includes('--resume'))
})

test('a usage-limit result is surfaced as a quota error with its reset time when given', async () => {
  const withReset = fakeClaude(
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: true,
        result: 'Claude AI usage limit reached|1767225600',
      },
    ],
    1,
  )
  const noReset = fakeClaude(
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: true,
        result: '5-hour limit reached ∙ resets 3pm',
      },
    ],
    1,
  )

  const a = (await collect(new ClaudeCodeAdapter({ bin: withReset.bin }), ctx())).find(
    (e) => e.type === 'error',
  )
  const b = (await collect(new ClaudeCodeAdapter({ bin: noReset.bin }), ctx())).find(
    (e) => e.type === 'error',
  )

  assert.deepEqual(a, {
    type: 'error',
    message: 'Claude AI usage limit reached|1767225600',
    kind: 'quota',
    retryAt: 1767225600000,
  })
  assert.deepEqual(b, {
    type: 'error',
    message: '5-hour limit reached ∙ resets 3pm',
    kind: 'quota',
  })
})

test('the agent cannot move its session into another worktree and does not inherit a parent claude session', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  process.env.CLAUDECODE = '1'
  process.env.CLAUDE_CODE_ENTRYPOINT = 'cli'
  try {
    await collect(new ClaudeCodeAdapter({ bin }), ctx())
  } finally {
    delete process.env.CLAUDECODE
    delete process.env.CLAUDE_CODE_ENTRYPOINT
  }

  const { argv, env } = JSON.parse(readFileSync(argsFile, 'utf8'))
  assert.equal(argv[argv.indexOf('--disallowedTools') + 1], 'EnterWorktree,ExitWorktree')
  assert.equal(env.CLAUDECODE, undefined)
  assert.equal(env.CLAUDE_CODE_ENTRYPOINT, undefined)
  assert.equal(env.SA_TICKET, 'T-1')
})

test('cancel stops the agent together with the processes it started', async () => {
  const dir = tempDir('sa-claude-')
  const pidFile = join(dir, 'grandchild.pid')
  const bin = join(dir, 'claude')
  writeFileSync(
    bin,
    `#!/usr/bin/env node
const { spawn } = require('child_process')
const c = spawn('sleep', ['30'], { stdio: 'ignore' })
require('fs').writeFileSync(${JSON.stringify(pidFile)}, String(c.pid))
setInterval(() => {}, 1000)
`,
  )
  chmodSync(bin, 0o755)
  const adapter = new ClaudeCodeAdapter({ bin })
  const h = await adapter.start(ctx())
  const drained = (async () => {
    for await (const _ of adapter.events(h)) {
      /* drain */
    }
  })()
  // writeFileSync creates the file before it fills it: wait for the pid, not just the file.
  let grandchild = 0
  while (!grandchild) {
    await new Promise((r) => setTimeout(r, 20))
    grandchild = existsSync(pidFile) ? Number(readFileSync(pidFile, 'utf8')) : 0
  }

  await adapter.cancel(h)
  await drained

  // A killed process lingers until it is reaped; give it a moment, and say what it was if it stays.
  const gone = async () => {
    for (let i = 0; i < 100; i++) {
      try {
        process.kill(grandchild, 0)
      } catch {
        return true
      }
      await new Promise((r) => setTimeout(r, 20))
    }
    return false
  }
  assert.ok(
    await gone(),
    `grandchild still there 2s after cancel:\n${spawnSync('ps', ['-o', 'pid,ppid,stat,comm', '-p', String(grandchild)]).stdout}`,
  )
})

test('probe reports the installed version, or why the agent cannot run', async () => {
  const dir = tempDir('sa-claude-')
  const good = join(dir, 'claude')
  writeFileSync(
    good,
    `#!/bin/sh\n[ "$1" = "--version" ] && echo "2.1.7 (Claude Code)" && exit 0\nexit 1\n`,
  )
  chmodSync(good, 0o755)

  assert.deepEqual(await new ClaudeCodeAdapter({ bin: good }).probe({ PATH: process.env.PATH }), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unknown',
  })
  const missing = await new ClaudeCodeAdapter({ bin: join(dir, 'nope') }).probe()
  assert.equal(missing.ok, false)
  assert.match(String(missing.error), /ENOENT|not found/i)
})

function fakeAuthClaude(authBody: string): string {
  const dir = tempDir('sa-claude-auth-')
  const bin = join(dir, 'claude')
  writeFileSync(
    bin,
    `#!/usr/bin/env node
if (process.argv.includes('--version')) {
  process.stdout.write('2.1.7 (Claude Code)\\n')
  process.exit(0)
}
if (process.argv[2] === 'auth' && process.argv[3] === 'status') {
  ${authBody}
} else {
  process.exit(1)
}
`,
  )
  chmodSync(bin, 0o755)
  return bin
}

test('probe parses Claude auth status across API keys, JSON, ANSI, malformed JSON, plain text, unknown subcommands, and timeouts', async () => {
  const baseEnv = { PATH: process.env.PATH }

  // API key fast path skips CLI auth probe.
  const failingAuthBin = fakeAuthClaude('process.exit(1)')
  assert.deepEqual(
    await new ClaudeCodeAdapter({ bin: failingAuthBin }).probe({
      ...baseEnv,
      ANTHROPIC_API_KEY: 'sk-ant-test',
    }),
    {
      ok: true,
      version: '2.1.7',
      authStatus: 'authenticated',
      authDetail: 'ANTHROPIC_API_KEY set',
    },
  )

  // JSON loggedIn with and without authMethod (including ANSI escapes).
  const jsonWithMethod = fakeAuthClaude(
    `process.stdout.write('\\x1b[32m{"loggedIn":true,"authMethod":" claude.ai "}\\x1b[0m\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: jsonWithMethod }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'authenticated',
    authDetail: 'logged in (claude.ai)',
  })

  const jsonNoMethod = fakeAuthClaude(
    `process.stdout.write(JSON.stringify({ loggedIn: true, authMethod: '   ' }) + '\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: jsonNoMethod }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'authenticated',
    authDetail: 'logged in',
  })

  const jsonLoggedOut = fakeAuthClaude(
    `process.stdout.write(JSON.stringify({ loggedIn: false }) + '\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: jsonLoggedOut }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unauthenticated',
    authDetail: 'not logged in (run `claude auth login`)',
  })

  // Claude JSON parser ignores `authenticated` (Codex-only field) and respects res.ok guard.
  const jsonCodexOnlyField = fakeAuthClaude(
    `process.stdout.write(JSON.stringify({ authenticated: true }) + '\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: jsonCodexOnlyField }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unknown',
  })

  // Malformed JSON starting with `{` falls through to plain-text parsing.
  const malformedUnauthed = fakeAuthClaude(
    `process.stdout.write('{broken json: not logged in\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: malformedUnauthed }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unauthenticated',
    authDetail: 'not logged in (run `claude auth login`)',
  })

  const malformedAuthed = fakeAuthClaude(
    `process.stdout.write('{broken json: logged in\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: malformedAuthed }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'authenticated',
    authDetail: 'CLI session active',
  })

  // Unknown subcommand returns unknown.
  const unknownCmd = fakeAuthClaude(
    `process.stderr.write("error: unknown subcommand 'status'\\n"); process.exit(1)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: unknownCmd }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unknown',
  })

  // Plain-text ANSI output: unauthenticated, authenticated when ok, unknown when non-zero exit.
  const plainUnauthed = fakeAuthClaude(
    `process.stderr.write('\\x1b[31mPlease log in\\x1b[0m\\n'); process.exit(1)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: plainUnauthed }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unauthenticated',
    authDetail: 'not logged in (run `claude auth login`)',
  })

  const plainAuthedOk = fakeAuthClaude(
    `process.stdout.write('\\x1b[32mLogged in as dev@example.com\\x1b[0m\\n'); process.exit(0)`,
  )
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: plainAuthedOk }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'authenticated',
    authDetail: 'CLI session active',
  })

  const plainAuthedNonZero = fakeAuthClaude(`process.stdout.write('Logged in\\n'); process.exit(1)`)
  assert.deepEqual(await new ClaudeCodeAdapter({ bin: plainAuthedNonZero }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unknown',
  })

  // Timeout reports unknown with adapter-specific timeout detail.
  const slowBin = fakeAuthClaude(`setTimeout(() => process.exit(0), 5000)`)
  class FastTimeoutClaudeAdapter extends ClaudeCodeAdapter {
    protected override execProbe(args: string[], env: NodeJS.ProcessEnv) {
      return super.execProbe(args, env, 50)
    }
  }
  assert.deepEqual(await new FastTimeoutClaudeAdapter({ bin: slowBin }).probe(baseEnv), {
    ok: true,
    version: '2.1.7',
    authStatus: 'unknown',
    authDetail: 'auth status check timed out',
  })
})

test('skills are loaded through a throwaway plugin directory, not written into the workspace', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  const skillDir = tempDir('sa-skill-')
  writeFileSync(join(skillDir, 'SKILL.md'), '---\nname: code-style\n---\nUse tabs.\n')
  const c = ctx({ skills: [{ name: 'acme-ops/code-style', version: 'c3d4', dir: skillDir }] })

  await collect(new ClaudeCodeAdapter({ bin }), c)

  const { argv } = JSON.parse(readFileSync(argsFile, 'utf8'))
  const plugin = argv[argv.indexOf('--plugin-dir') + 1]
  assert.ok(argv.includes('--plugin-dir'))
  assert.equal(
    JSON.parse(readFileSync(join(plugin, '.claude-plugin', 'plugin.json'), 'utf8')).name,
    'superagent',
  )
  assert.match(
    readFileSync(join(plugin, 'skills', 'acme-ops-code-style', 'SKILL.md'), 'utf8'),
    /Use tabs\./,
  )
  assert.ok(!existsSync(join(c.dir, '.claude')))
})

test('the agent may read the context file, which lives outside its working directory', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  const runDir = tempDir('sa-run-')
  const c = ctx({ contextFile: join(runDir, 'context.json') })

  await collect(new ClaudeCodeAdapter({ bin }), c)

  const { argv } = JSON.parse(readFileSync(argsFile, 'utf8'))
  assert.equal(argv[argv.indexOf('--add-dir') + 1], runDir)
})

test('a review run cannot use the file-editing tools', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])

  await collect(new ClaudeCodeAdapter({ bin }), ctx({ role: 'review' }))

  const { argv } = JSON.parse(readFileSync(argsFile, 'utf8'))
  assert.equal(
    argv[argv.indexOf('--disallowedTools') + 1],
    'EnterWorktree,ExitWorktree,Edit,Write,NotebookEdit',
  )
})

test('a ready report may carry a deliverable for the person; an empty one is left out', async () => {
  const deliverable = {
    title: 'Reading for Monday',
    body: '1. Lease-based scheduling',
    links: ['https://example.com/a'],
  }
  const block = (d: object) =>
    '```superagent-report\n' +
    JSON.stringify({ status: 'ready', summary: 'Five articles', deliverable: d }) +
    '\n```'
  const { bin } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: block(deliverable) },
  ])
  const { bin: emptyBin } = fakeClaude([
    {
      type: 'result',
      subtype: 'success',
      is_error: false,
      result: block({ title: 'x', body: ' ' }),
    },
  ])

  const events = await collect(new ClaudeCodeAdapter({ bin }), ctx())
  const empty = await collect(new ClaudeCodeAdapter({ bin: emptyBin }), ctx())

  assert.deepEqual(
    events.find((e) => e.type === 'report'),
    { type: 'report', status: 'ready', summary: 'Five articles', deliverable },
  )
  assert.deepEqual(
    empty.find((e) => e.type === 'report'),
    { type: 'report', status: 'ready', summary: 'Five articles' },
  )
})

test('extraDirs grants --add-dir read access on both initial and resumed runs, deduplicating contextDir', async () => {
  const { bin, argsFile } = fakeClaudeRuns([
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: false,
        session_id: 's-extra',
        result: report,
      },
    ],
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: false,
        session_id: 's-extra',
        result: report,
      },
    ],
  ])
  const runDir = tempDir('sa-run-extra-')
  const docDir = tempDir('sa-doc-extra-')
  const logDir = tempDir('sa-log-extra-')

  const adapter = new ClaudeCodeAdapter({ bin })
  await collect(
    adapter,
    ctx({ contextFile: join(runDir, 'context.json'), extraDirs: [docDir, runDir, logDir, docDir] }),
  )
  await collect(
    adapter,
    ctx({
      contextFile: join(runDir, 'context.json'),
      extraDirs: [docDir, logDir],
      resumeRef: 's-extra',
    }),
  )

  const readAddDirs = (argv: string[]) => {
    const out: string[] = []
    for (let i = 0; i < argv.length; i++) {
      if (argv[i] === '--add-dir' && argv[i + 1]) out.push(argv[i + 1])
    }
    return out
  }
  const run1 = JSON.parse(readFileSync(`${argsFile}.1`, 'utf8'))
  const run2 = JSON.parse(readFileSync(`${argsFile}.2`, 'utf8'))
  assert.deepEqual(readAddDirs(run1.argv), [runDir, docDir, logDir])
  assert.deepEqual(readAddDirs(run2.argv), [runDir, docDir, logDir])
})

test('permanent model and auth failures are classified as environment errors rather than transient or quota', async () => {
  const unavailable = fakeClaude(
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: true,
        result:
          'API Error: 502 Devin: This model is no longer available for your account. Please switch to a different model. (HTTP 502)',
      },
    ],
    1,
  )
  const loggedOut = fakeClaude(
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: true,
        result: 'Not logged in · Please run /login',
      },
    ],
    1,
  )
  const quota = fakeClaude(
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: true,
        result: 'API Error: 429 rate limit reached',
      },
    ],
    1,
  )

  const a = (await collect(new ClaudeCodeAdapter({ bin: unavailable.bin }), ctx())).find(
    (e) => e.type === 'error',
  )
  const b = (await collect(new ClaudeCodeAdapter({ bin: loggedOut.bin }), ctx())).find(
    (e) => e.type === 'error',
  )
  const c = (await collect(new ClaudeCodeAdapter({ bin: quota.bin }), ctx())).find(
    (e) => e.type === 'error',
  )

  assert.equal(a?.kind, 'environment')
  assert.equal(b?.kind, 'environment')
  assert.equal(c?.kind, 'quota')
})

test('passes --effort when effort is configured and omits it otherwise', async () => {
  const withEffort = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, session_id: 's1', result: report },
  ])
  const withoutEffort = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, session_id: 's2', result: report },
  ])

  await collect(new ClaudeCodeAdapter({ bin: withEffort.bin, effort: 'high' }), ctx())
  await collect(new ClaudeCodeAdapter({ bin: withoutEffort.bin }), ctx())

  const argvWith = JSON.parse(readFileSync(withEffort.argsFile, 'utf8')).argv as string[]
  const argvWithout = JSON.parse(readFileSync(withoutEffort.argsFile, 'utf8')).argv as string[]
  assert.equal(argvWith[argvWith.indexOf('--effort') + 1], 'high')
  assert.ok(!argvWithout.includes('--effort'))
})

test('caps CLAUDE_CODE_MAX_RETRIES to 2 by default and preserves explicit user override', async () => {
  const prev = process.env.CLAUDE_CODE_MAX_RETRIES
  delete process.env.CLAUDE_CODE_MAX_RETRIES
  try {
    const def = fakeClaude([
      { type: 'result', subtype: 'success', is_error: false, session_id: 's1', result: report },
    ])
    await collect(new ClaudeCodeAdapter({ bin: def.bin }), ctx())
    const envDef = JSON.parse(readFileSync(def.argsFile, 'utf8')).env as Record<string, string>
    assert.equal(envDef.CLAUDE_CODE_MAX_RETRIES, '2')

    process.env.CLAUDE_CODE_MAX_RETRIES = '5'
    const custom = fakeClaude([
      { type: 'result', subtype: 'success', is_error: false, session_id: 's2', result: report },
    ])
    await collect(new ClaudeCodeAdapter({ bin: custom.bin }), ctx())
    const envCustom = JSON.parse(readFileSync(custom.argsFile, 'utf8')).env as Record<
      string,
      string
    >
    assert.equal(envCustom.CLAUDE_CODE_MAX_RETRIES, '5')
  } finally {
    if (prev === undefined) delete process.env.CLAUDE_CODE_MAX_RETRIES
    else process.env.CLAUDE_CODE_MAX_RETRIES = prev
  }
})

test('synthetic API error messages are not emitted as assistant text and still surface as environment errors', async () => {
  const errorMsg =
    'API Error: 502 Devin: This model is no longer available for your account. Please switch to a different model. (HTTP 502)'
  const withResult = fakeClaude(
    [
      { type: 'system', subtype: 'init', session_id: 's-synth-1' },
      {
        type: 'assistant',
        is_api_error_message: true,
        message: { model: '<synthetic>', content: [{ type: 'text', text: errorMsg }] },
      },
      { type: 'result', subtype: 'success', is_error: true, result: errorMsg },
    ],
    1,
  )
  const withoutResult = fakeClaude(
    [
      { type: 'system', subtype: 'init', session_id: 's-synth-2' },
      {
        type: 'assistant',
        message: { model: '<synthetic>', content: [{ type: 'text', text: errorMsg }] },
      },
    ],
    1,
  )

  const ev1 = await collect(new ClaudeCodeAdapter({ bin: withResult.bin }), ctx())
  const ev2 = await collect(new ClaudeCodeAdapter({ bin: withoutResult.bin }), ctx())

  assert.equal(
    ev1.some((e) => e.type === 'text'),
    false,
  )
  assert.deepEqual(
    ev1.find((e) => e.type === 'error'),
    { type: 'error', message: errorMsg, kind: 'environment' },
  )
  assert.equal(
    ev2.some((e) => e.type === 'text'),
    false,
  )
  assert.deepEqual(
    ev2.find((e) => e.type === 'error'),
    { type: 'error', message: errorMsg, kind: 'environment' },
  )
})

test('spawn ENOENT error is captured and classified as an environment error', async () => {
  const missingBin = join(tempDir('sa-claude-missing-'), 'nonexistent-claude')
  const evs = await collect(new ClaudeCodeAdapter({ bin: missingBin }), ctx())
  const err = evs.find((e) => e.type === 'error')
  assert.ok(err && err.type === 'error')
  assert.match(err.message, /ENOENT/)
  assert.equal(err.kind, 'environment')
})

test('thinking block emits thinking text, pairs tool_use callId/target/output, and strips verbose fields when redactVerbose is set', async () => {
  const { bin } = fakeClaude([
    { type: 'system', subtype: 'init', session_id: 'sess-rich' },
    {
      type: 'assistant',
      message: {
        content: [
          { type: 'thinking', thinking: 'TOP_SECRET_CHAIN_OF_THOUGHT' },
          { type: 'tool_use', id: 'tu-1', name: 'Read', input: { file_path: 'src/hub/plans.ts' } },
          {
            type: 'tool_use',
            id: 'tu-2',
            name: 'Grep',
            input: { pattern: 'inspectTask', path: 'src/hub' },
          },
          {
            type: 'tool_use',
            id: 'tu-3',
            name: 'TodoWrite',
            input: { todos: [{ content: 'Run tests', status: 'in_progress' }] },
          },
        ],
      },
    },
    {
      type: 'user',
      message: {
        content: [
          { type: 'tool_result', tool_use_id: 'tu-1', is_error: false, content: 'line1\nline2' },
          {
            type: 'tool_result',
            tool_use_id: 'tu-2',
            is_error: true,
            content: [{ type: 'text', text: 'rg exited 2\nstderr line' }],
          },
          { type: 'tool_result', tool_use_id: 'tu-3', is_error: false, content: 'ok' },
        ],
      },
    },
    {
      type: 'result',
      subtype: 'success',
      is_error: false,
      session_id: 'sess-rich',
      result: report,
    },
  ])

  const events = await collect(new ClaudeCodeAdapter({ bin }), ctx())
  assert.deepEqual(
    events.filter((e) => e.type === 'thinking' || e.type === 'tool' || e.type === 'tool_result'),
    [
      { type: 'thinking', text: 'TOP_SECRET_CHAIN_OF_THOUGHT' },
      { type: 'tool', name: 'Read', callId: 'tu-1', target: 'src/hub/plans.ts' },
      { type: 'tool', name: 'Grep', callId: 'tu-2', target: 'inspectTask in src/hub' },
      {
        type: 'tool',
        name: 'TodoWrite',
        callId: 'tu-3',
        target: '0/1 · Run tests',
        todos: [{ content: 'Run tests', status: 'in_progress' }],
      },
      { type: 'tool_result', callId: 'tu-1', name: 'Read', ok: true, output: '已读取 2 行' },
      {
        type: 'tool_result',
        callId: 'tu-2',
        name: 'Grep',
        ok: false,
        detail: 'rg exited 2 stderr line',
        output: 'rg exited 2\nstderr line',
      },
      { type: 'tool_result', callId: 'tu-3', name: 'TodoWrite', ok: true, output: 'ok' },
    ],
  )

  const redacted = await collect(new ClaudeCodeAdapter({ bin }), ctx({ redactVerbose: true }))
  assert.equal(JSON.stringify(redacted).includes('TOP_SECRET_CHAIN_OF_THOUGHT'), false)
  assert.equal(
    redacted.some((e) => e.type === 'thinking' && Boolean(e.text)),
    false,
  )
  assert.equal(
    redacted.some((e) => e.type === 'tool_result' && Boolean(e.output)),
    false,
  )
  assert.equal(
    redacted.some((e) => e.type === 'tool' && Boolean(e.inputSummary)),
    false,
  )
})

test('passes typed permissionMode on both new and resume turns without duplicating legacy args', async () => {
  const { bin, argsFile } = fakeClaudeRuns([
    [{ type: 'result', subtype: 'success', is_error: false, result: report }],
    [{ type: 'result', subtype: 'success', is_error: false, result: report }],
  ])
  const adapter = new ClaudeCodeAdapter({ bin, permissionMode: 'acceptEdits' })
  await collect(adapter, ctx())
  await collect(adapter, ctx({ resumeRef: 'sess-123' }))

  const first = JSON.parse(readFileSync(`${argsFile}.1`, 'utf8')).argv as string[]
  const second = JSON.parse(readFileSync(`${argsFile}.2`, 'utf8')).argv as string[]
  assert.equal(first[first.indexOf('--permission-mode') + 1], 'acceptEdits')
  assert.equal(second[second.indexOf('--permission-mode') + 1], 'acceptEdits')
  assert.equal(first.filter((a) => a === '--permission-mode').length, 1)
  assert.equal(second.filter((a) => a === '--permission-mode').length, 1)

  // Legacy profile with --permission-mode in extraArgs emits the flag once.
  const legacyRun = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  await collect(
    new ClaudeCodeAdapter({
      bin: legacyRun.bin,
      extraArgs: ['--permission-mode', 'bypassPermissions'],
    }),
    ctx(),
  )
  const legacyArgv = JSON.parse(readFileSync(legacyRun.argsFile, 'utf8')).argv as string[]
  assert.equal(legacyArgv.filter((a) => a === '--permission-mode').length, 1)
  assert.equal(legacyArgv[legacyArgv.indexOf('--permission-mode') + 1], 'bypassPermissions')
})

test('read-only context overrides bypassPermissions in both typed permissionMode and legacy extraArgs', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  await collect(
    new ClaudeCodeAdapter({
      bin,
      permissionMode: 'bypassPermissions',
      extraArgs: ['--permission-mode', 'bypassPermissions', '--dangerously-skip-permissions'],
    }),
    ctx({ role: 'review' }),
  )
  const { argv } = JSON.parse(readFileSync(argsFile, 'utf8')) as { argv: string[] }
  assert.equal(
    argv[argv.indexOf('--disallowedTools') + 1],
    'EnterWorktree,ExitWorktree,Edit,Write,NotebookEdit',
  )
  assert.equal(argv.filter((a) => a === '--permission-mode').length, 1)
  assert.equal(argv[argv.indexOf('--permission-mode') + 1], 'plan')
  assert.equal(argv.includes('bypassPermissions'), false)
  assert.equal(argv.includes('--dangerously-skip-permissions'), false)
})

test('typed permissionMode strips --dangerously-skip-permissions from extraArgs on normal turns', async () => {
  const { bin, argsFile } = fakeClaude([
    { type: 'result', subtype: 'success', is_error: false, result: report },
  ])
  await collect(
    new ClaudeCodeAdapter({
      bin,
      permissionMode: 'acceptEdits',
      extraArgs: ['--dangerously-skip-permissions', '--verbose'],
    }),
    ctx(),
  )
  const { argv } = JSON.parse(readFileSync(argsFile, 'utf8')) as { argv: string[] }
  assert.equal(argv[argv.indexOf('--permission-mode') + 1], 'acceptEdits')
  assert.equal(argv.includes('--dangerously-skip-permissions'), false)
  assert.equal(argv.includes('--verbose'), true)
})

test('per-assignment permissionMode and effort override profile defaults on new and resume turns', async () => {
  const { bin, argsFile } = fakeClaudeRuns([
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: false,
        session_id: 's-override',
        result: report,
      },
    ],
    [
      {
        type: 'result',
        subtype: 'success',
        is_error: false,
        session_id: 's-override',
        result: report,
      },
    ],
  ])
  const adapter = new ClaudeCodeAdapter({
    bin,
    permissionMode: 'bypassPermissions',
    effort: 'low',
    extraArgs: ['--permission-mode', 'bypassPermissions'],
  })

  await collect(adapter, ctx({ permissionMode: 'acceptEdits', effort: 'high' }))
  await collect(
    adapter,
    ctx({
      resumeRef: 's-override',
      permissionMode: 'plan',
      effort: 'max',
    }),
  )

  const run1 = JSON.parse(readFileSync(`${argsFile}.1`, 'utf8')).argv as string[]
  const run2 = JSON.parse(readFileSync(`${argsFile}.2`, 'utf8')).argv as string[]

  assert.equal(run1.filter((a) => a === '--permission-mode').length, 1)
  assert.equal(run1[run1.indexOf('--permission-mode') + 1], 'acceptEdits')
  assert.equal(run1[run1.indexOf('--effort') + 1], 'high')

  assert.equal(run2.filter((a) => a === '--permission-mode').length, 1)
  assert.equal(run2[run2.indexOf('--permission-mode') + 1], 'plan')
  assert.equal(run2[run2.indexOf('--effort') + 1], 'max')
  assert.equal(
    run2[run2.indexOf('--disallowedTools') + 1],
    'EnterWorktree,ExitWorktree,Edit,Write,NotebookEdit',
  )
})
