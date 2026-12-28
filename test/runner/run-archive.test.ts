import { test } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import type { ExecutorEvents, Outcome, RunSummary } from '../../src/protocol/assignment.ts'
import { fakeClaudeBin, reportBlock, type FakeRun } from '../support/fake-claude.ts'
import { tempDbPath } from '../support/fakes.ts'

const ready = reportBlock({
  status: 'ready',
  summary: 'Fixed',
  pr: 'https://github.com/acme/app/pull/456',
})

// Runs one Assignment through a real Runner + Claude Code adapter against a fake `claude`.
async function runOnce(runs: FakeRun[]) {
  const workRoot = tempDbPath() + '.work'
  const runner = new Runner({
    agent: new ClaudeCodeAdapter({ bin: fakeClaudeBin(runs) }),
    workRoot,
  })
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
  runner.launch({
    assignmentId: 'A-1',
    ticketId: 'T-1',
    shortName: 't-1',
    prompt: 'Fix the parser',
    context: [
      {
        source: 'github',
        author: 'alice',
        url: 'https://github.com/acme/app/issues/1',
        text: 'please fix',
      },
    ],
  })
  await runner.idle()
  const dir = join(workRoot, '.runs', 'A-1')
  const read = (name: string) => readFileSync(join(dir, name), 'utf8')
  const json = (name: string) => JSON.parse(read(name))
  return { dir, read, json, outcome: outcome! }
}

test('a finished run leaves invocation, raw stream, context and a summary behind', async () => {
  process.env.TEST_API_SECRET = 's3cret-value'
  const r = await runOnce([
    {
      stdout: [
        { type: 'system', subtype: 'init', session_id: 'sess-1' },
        {
          type: 'result',
          subtype: 'success',
          is_error: false,
          result: ready,
          usage: { input_tokens: 120, output_tokens: 30 },
          total_cost_usd: 0.42,
        },
      ],
    },
  ])
  delete process.env.TEST_API_SECRET

  const invocation = r.json('invocation.json')
  assert.equal(invocation.agent, 'claude_code')
  assert.equal(invocation.argv[0], '-p')
  assert.ok(invocation.envNames.includes('TEST_API_SECRET'))
  assert.doesNotMatch(r.read('invocation.json'), /s3cret-value/)
  assert.match(r.read('stream.jsonl'), /"session_id":"sess-1"/)
  assert.equal(r.json('context.json').items[0].text, 'please fix')

  const summary: RunSummary = r.json('summary.json')
  assert.deepEqual(
    [summary.outcome, summary.exitCodes, summary.repairs, summary.usage],
    ['turn_end', [0], 0, { inputTokens: 120, outputTokens: 30, costUsd: 0.42 }],
  )
  assert.ok(summary.startedAt <= summary.firstEventAt! && summary.firstEventAt! <= summary.endedAt)
})

test('each rewrite of the report is kept as its own segment of the stream', async () => {
  const r = await runOnce([
    { stdout: [{ type: 'result', subtype: 'success', is_error: false, result: 'All done.' }] },
    { stdout: [{ type: 'result', subtype: 'success', is_error: false, result: ready }] },
  ])

  const segments = r
    .read('stream.jsonl')
    .trim()
    .split('\n')
    .map((l) => JSON.parse(l))
    .filter((l) => l.type === 'superagent.turn')
  assert.deepEqual(
    segments.map((s) => s.purpose),
    ['work', 'repair'],
  )
  assert.equal(r.json('summary.json').repairs, 1)
  assert.deepEqual(r.json('summary.json').exitCodes, [0, 0])
})

test('a failed run keeps stderr and the error in its summary, and the hub is told where the archive is', async () => {
  const r = await runOnce([{ stdout: [], stderr: 'fatal: not logged in\n', exitCode: 1 }])

  assert.match(r.read('stderr.log'), /not logged in/)
  const summary: RunSummary = r.json('summary.json')
  assert.deepEqual(
    [summary.outcome, summary.failure, summary.exitCodes],
    ['error', 'environment', [1]],
  )
  assert.equal(summary.firstEventAt, undefined)
  assert.equal(r.outcome.run?.archive, r.dir)
  assert.ok(existsSync(join(r.outcome.run!.archive, 'summary.json')))
})

test('system init and synthetic API error frames do not mark the assignment accepted', async () => {
  const workRoot = tempDbPath() + '.work'
  const errMsg =
    'API Error: 502 Devin: This model is no longer available for your account. Please switch to a different model. (HTTP 502)'
  const bin = fakeClaudeBin([
    {
      stdout: [
        { type: 'system', subtype: 'init', session_id: 'sess-unaccepted' },
        {
          type: 'assistant',
          is_api_error_message: true,
          message: { model: '<synthetic>', content: [{ type: 'text', text: errMsg }] },
        },
        { type: 'result', subtype: 'success', is_error: true, result: errMsg },
      ],
      exitCode: 1,
    },
  ])
  const runner = new Runner({ agent: new ClaudeCodeAdapter({ bin }), workRoot })
  let acceptedCalls = 0
  let outcome: Outcome | undefined
  runner.attach({
    started() {},
    accepted() {
      acceptedCalls++
    },
    report() {},
    ended(_id, o) {
      outcome = o
    },
  })
  runner.launch({
    assignmentId: 'A-synth',
    ticketId: 'T-1',
    shortName: 't-1',
    prompt: 'Fix the parser',
    context: [],
  })
  await runner.idle()

  assert.equal(acceptedCalls, 0)
  assert.equal(outcome?.reason, 'error')
  if (outcome?.reason === 'error') assert.equal(outcome.kind, 'environment')
  const summary: RunSummary = JSON.parse(
    readFileSync(join(workRoot, '.runs', 'A-synth', 'summary.json'), 'utf8'),
  )
  assert.equal(summary.firstEventAt, undefined)
  assert.equal(summary.failure, 'environment')
})
