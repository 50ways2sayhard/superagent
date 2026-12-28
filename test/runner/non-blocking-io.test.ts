import { test } from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import {
  appendFileSync,
  chmodSync,
  existsSync,
  mkdirSync,
  readFileSync,
  writeFileSync,
} from 'node:fs'
import { join } from 'node:path'
import { monitorEventLoopDelay, performance } from 'node:perf_hooks'
import { RunArchiveWriter } from '../../src/adapters/runner/archive.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import { CodexAdapter } from '../../src/adapters/runner/agents/codex.ts'
import {
  CliAgent,
  type CliHandle,
  type TurnReader,
} from '../../src/adapters/runner/agents/cli-agent.ts'
import type { AssignmentContext, InstalledSkill } from '../../src/adapters/runner/agents/adapter.ts'
import type { ExecutorEvents, Outcome } from '../../src/protocol/assignment.ts'
import { fakeClaudeBin, reportBlock } from '../support/fake-claude.ts'
import { fakeCli, reportBlock as fakeCliReportBlock } from '../support/fake-cli.ts'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const ready = reportBlock({ status: 'ready', summary: 'Done' })

test('stream write errors are logged and swallowed without rejecting Runner.run', async () => {
  const workRoot = tempDbPath() + '.work'
  const runDir = join(workRoot, '.runs', 'A-err')
  // Pre-create stream.jsonl and stderr.log as directories so createWriteStream fails with EISDIR.
  mkdirSync(join(runDir, 'stream.jsonl'), { recursive: true })
  mkdirSync(join(runDir, 'stderr.log'), { recursive: true })

  const bin = fakeClaudeBin([
    {
      stdout: [
        { type: 'system', subtype: 'init', session_id: 'sess-err' },
        { type: 'result', subtype: 'success', is_error: false, result: ready },
      ],
      stderr: 'some warning on stderr\n',
    },
  ])
  const runner = new Runner({ agent: new ClaudeCodeAdapter({ bin }), workRoot })
  let outcome: Outcome | undefined
  const events: ExecutorEvents = {
    started() {},
    accepted() {},
    report() {},
    ended(_id, o) {
      outcome = o
    },
  }
  runner.attach(events)

  const logged: string[] = []
  const origError = console.error
  console.error = (...args: unknown[]) => {
    logged.push(args.map(String).join(' '))
  }
  try {
    runner.launch({
      assignmentId: 'A-err',
      ticketId: 'T-1',
      shortName: 't-1',
      prompt: 'Fix the parser',
      context: [{ source: 'github', author: 'alice', url: 'https://example.com/1', text: 'hi' }],
    })
    await runner.idle()
  } finally {
    console.error = origError
  }

  assert.equal(outcome?.reason, 'turn_end')
  assert.ok(
    logged.some((m) => m.includes('run archive') && m.includes('EISDIR')),
    `expected EISDIR log, got: ${logged.join('; ')}`,
  )
  assert.equal(JSON.parse(readFileSync(join(runDir, 'context.json'), 'utf8')).items[0].text, 'hi')
  assert.equal(JSON.parse(readFileSync(join(runDir, 'summary.json'), 'utf8')).outcome, 'turn_end')
})

test('writeContext remains strict and fails the assignment before spawning the agent', async () => {
  const workRoot = tempDbPath() + '.work'
  const runDir = join(workRoot, '.runs', 'A-ctx-fail')
  // Pre-create context.json as a directory so writeFile fails with EISDIR.
  mkdirSync(join(runDir, 'context.json'), { recursive: true })

  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'ok' }])
  const runner = new Runner({ agent, workRoot })
  let outcome: Outcome | undefined
  runner.attach({
    started() {},
    accepted() {},
    report() {},
    ended(_id, o) {
      outcome = o
    },
  })

  runner.launch({
    assignmentId: 'A-ctx-fail',
    ticketId: 'T-1',
    shortName: 't-1',
    prompt: 'Fix the parser',
    context: [],
  })
  await runner.idle()

  assert.equal(agent.starts.length, 0)
  assert.equal(outcome?.reason, 'error')
  assert.match(outcome?.reason === 'error' ? outcome.message : '', /EISDIR/)
})

test('cancelling a running assignment closes archive streams cleanly and flushes written lines', async () => {
  const binDir = tempDir('sa-cancel-bin-')
  const bin = join(binDir, 'claude')
  writeFileSync(
    bin,
    `#!/usr/bin/env node
process.stdout.write(JSON.stringify({ type: 'system', subtype: 'init', session_id: 'sess-cancel' }) + '\\n')
process.stdout.write(JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'working...' }] } }) + '\\n')
setInterval(() => {}, 1000)
`,
  )
  chmodSync(bin, 0o755)

  const workRoot = tempDbPath() + '.work'
  const runner = new Runner({ agent: new ClaudeCodeAdapter({ bin }), workRoot })
  let resolveAccepted!: () => void
  const accepted = new Promise<void>((r) => {
    resolveAccepted = r
  })
  let ended = false
  runner.attach({
    started() {},
    accepted() {
      resolveAccepted()
    },
    report() {},
    ended() {
      ended = true
    },
  })

  runner.launch({
    assignmentId: 'A-cancel',
    ticketId: 'T-1',
    shortName: 't-1',
    prompt: 'Long job',
    context: [],
  })
  await accepted
  await runner.cancel('A-cancel')
  await runner.idle()

  assert.equal(ended, false)
  const stream = readFileSync(join(workRoot, '.runs', 'A-cancel', 'stream.jsonl'), 'utf8')
  assert.match(stream, /"session_id":"sess-cancel"/)
  assert.match(stream, /working\.\.\./)
})

test('multi-worker stdout streaming via RunArchiveWriter reduces event-loop lag compared to appendFileSync', async () => {
  const workers = 4
  const batches = 15
  const linesPerBatch = 300
  const linesPerWorker = batches * linesPerBatch
  const payload = JSON.stringify({
    type: 'assistant',
    message: { content: [{ type: 'text', text: 'x'.repeat(256) }] },
  })

  // 1. Measure synchronous appendFileSync baseline across multiple workers emitting bursts.
  const syncRoot = tempDir('sa-lag-sync-')
  const syncFiles = Array.from({ length: workers }, (_, i) => join(syncRoot, `worker-${i}.jsonl`))
  const syncHistogram = monitorEventLoopDelay({ resolution: 1 })
  syncHistogram.enable()
  await new Promise((r) => setImmediate(r))
  const syncStart = performance.now()
  for (let b = 0; b < batches; b++) {
    for (let i = 0; i < linesPerBatch; i++) {
      for (let w = 0; w < workers; w++) {
        appendFileSync(syncFiles[w], `${payload}\n`)
      }
    }
    await new Promise((r) => setImmediate(r))
  }
  const syncElapsedMs = performance.now() - syncStart
  syncHistogram.disable()
  const syncMeanLagMs = syncHistogram.mean / 1e6

  // 2. Measure non-blocking RunArchiveWriter across the exact same multi-worker burst shape.
  const asyncRoot = tempDir('sa-lag-async-')
  const writers = Array.from(
    { length: workers },
    (_, i) => new RunArchiveWriter(asyncRoot, `W-${i}`, 'claude_code'),
  )
  await Promise.all(writers.map((w) => w.init()))

  const asyncHistogram = monitorEventLoopDelay({ resolution: 1 })
  asyncHistogram.enable()
  await new Promise((r) => setImmediate(r))
  const asyncStart = performance.now()
  for (let b = 0; b < batches; b++) {
    for (let i = 0; i < linesPerBatch; i++) {
      const seq = b * linesPerBatch + i
      for (let w = 0; w < workers; w++) {
        writers[w].stdout(`${seq}:${payload}`)
      }
    }
    await new Promise((r) => setImmediate(r))
  }
  const asyncElapsedMs = performance.now() - asyncStart
  await Promise.all(writers.map((w) => w.close()))
  asyncHistogram.disable()
  const asyncMeanLagMs = asyncHistogram.mean / 1e6

  assert.ok(
    asyncElapsedMs < syncElapsedMs,
    `expected async streaming (${asyncElapsedMs.toFixed(2)}ms) < sync appendFileSync (${syncElapsedMs.toFixed(2)}ms)`,
  )
  assert.ok(
    asyncMeanLagMs < syncMeanLagMs,
    `expected async mean event-loop lag (${asyncMeanLagMs.toFixed(2)}ms) < sync mean lag (${syncMeanLagMs.toFixed(2)}ms)`,
  )

  // Verify every worker's stream.jsonl preserved all lines in exact order.
  for (let w = 0; w < workers; w++) {
    const lines = readFileSync(join(writers[w].dir, 'stream.jsonl'), 'utf8').trim().split('\n')
    assert.equal(lines.length, linesPerWorker)
    assert.ok(lines[0].startsWith('0:'))
    assert.ok(lines[linesPerWorker - 1].startsWith(`${linesPerWorker - 1}:`))
  }
})

function makeSkillFixture(baseDir: string, name: string, fileCount = 4): InstalledSkill {
  const dir = join(baseDir, name.replace(/\//g, '-'))
  mkdirSync(join(dir, 'refs'), { recursive: true })
  writeFileSync(join(dir, 'SKILL.md'), `---\nname: ${name}\n---\nSkill ${name}\n`)
  for (let i = 0; i < fileCount; i++) {
    writeFileSync(join(dir, 'refs', `doc-${i}.md`), `# ${name} doc ${i}\n${'line\n'.repeat(20)}`)
  }
  return { name, version: `v-${name}`, dir }
}

test('CliAgent.start awaits async installSkills before spawning the child process', async () => {
  const workDir = tempDir('sa-async-skill-order-')
  const marker = join(workDir, 'installed.marker')
  const binDir = tempDir('sa-async-skill-bin-')
  const bin = join(binDir, 'fake-agent')
  writeFileSync(
    bin,
    `#!/usr/bin/env node
const fs = require('fs')
const seen = fs.existsSync(${JSON.stringify(marker)})
process.stdout.write(JSON.stringify({ seen }) + '\\n')
`,
  )
  chmodSync(bin, 0o755)

  let sawMarkerInChild = false
  class AsyncSkillAgent extends CliAgent {
    kind = 'test_async'
    protected newRef(): string {
      return 'ref-1'
    }
    protected args(): string[] {
      return []
    }
    protected override async installSkills(): Promise<void> {
      await new Promise((r) => setTimeout(r, 30))
      writeFileSync(marker, 'ready')
    }
    protected reader(_h: CliHandle): TurnReader {
      return {
        line(msg) {
          if (msg.seen === true) sawMarkerInChild = true
          return []
        },
        end() {
          return { ok: true, text: ready }
        },
      }
    }
  }

  const agent = new AsyncSkillAgent(bin)
  const handle = await agent.start({
    ticketId: 'T-1',
    assignmentId: 'A-1',
    shortName: 't-1',
    dir: workDir,
    prompt: 'test',
    contextFile: '/dev/null',
    skills: [{ name: 's1', version: 'v1', dir: workDir }],
  })
  for await (const _ of agent.events(handle)) {
    // drain
  }

  assert.equal(sawMarkerInChild, true)
})

test('ClaudeCodeAdapter and CodexAdapter stage multiple skills concurrently via fs/promises', async () => {
  const fixturesRoot = tempDir('sa-multi-skills-')
  const skills = Array.from({ length: 6 }, (_, i) =>
    makeSkillFixture(fixturesRoot, `acme/skill-${i}`),
  )

  // ClaudeCodeAdapter
  const claudeBin = fakeClaudeBin([
    { stdout: [{ type: 'result', subtype: 'success', is_error: false, result: ready }] },
  ])
  const claudeArchiveDir = tempDir('sa-claude-arch-')
  const claudeCtx: AssignmentContext = {
    ticketId: 'T-1',
    assignmentId: 'A-multi-claude',
    shortName: 't-1',
    dir: tempDir('sa-claude-ws-'),
    prompt: 'p',
    contextFile: '/dev/null',
    archive: { dir: claudeArchiveDir, process() {}, stdout() {}, stderr() {}, exit() {} },
    skills,
  }
  const claude = new ClaudeCodeAdapter({ bin: claudeBin })
  const ch = await claude.start(claudeCtx)
  for await (const _ of claude.events(ch)) {
    // drain
  }
  const pluginDir = join(claudeArchiveDir, 'plugin-A-multi-claude')
  assert.equal(
    JSON.parse(readFileSync(join(pluginDir, '.claude-plugin', 'plugin.json'), 'utf8')).name,
    'superagent',
  )
  for (const s of skills) {
    const staged = join(pluginDir, 'skills', s.name.replace(/\//g, '-'))
    assert.ok(existsSync(join(staged, 'SKILL.md')))
    assert.ok(existsSync(join(staged, 'refs', 'doc-3.md')))
  }

  // CodexAdapter in a real git repo
  const codexReady = fakeCliReportBlock({ status: 'ready', summary: 'Done' })
  const { bin: codexBin } = fakeCli([
    {
      stdout: [
        { type: 'thread.started', thread_id: 'th-multi' },
        { type: 'item.completed', item: { id: 'i1', type: 'agent_message', text: codexReady } },
        { type: 'turn.completed', usage: { input_tokens: 1, output_tokens: 1 } },
      ],
    },
  ])
  const codexWs = tempDir('sa-codex-ws-')
  execFileSync('git', ['init'], { cwd: codexWs, stdio: 'ignore' })
  const codex = new CodexAdapter({ bin: codexBin })
  const xh = await codex.start({
    ticketId: 'T-1',
    assignmentId: 'A-multi-codex',
    shortName: 't-1',
    dir: codexWs,
    prompt: 'p',
    contextFile: '/dev/null',
    skills,
  })
  for await (const _ of codex.events(xh)) {
    // drain
  }
  const excludeText = readFileSync(join(codexWs, '.git', 'info', 'exclude'), 'utf8')
  for (const s of skills) {
    const slug = s.name.replace(/\//g, '-')
    assert.ok(existsSync(join(codexWs, '.agents', 'skills', slug, 'SKILL.md')))
    assert.ok(existsSync(join(codexWs, '.agents', 'skills', slug, 'refs', 'doc-3.md')))
    assert.ok(excludeText.includes(`/.agents/skills/${slug}/`))
  }
  assert.equal(
    execFileSync('git', ['status', '--porcelain'], { cwd: codexWs, encoding: 'utf8' }).trim(),
    '',
  )
})
