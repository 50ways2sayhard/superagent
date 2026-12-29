import { test } from 'node:test'
import assert from 'node:assert/strict'
import { chmodSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import type {
  AssignmentSpec,
  ExecutorEvents,
  Outcome,
  ProfileInfo,
} from '../../src/protocol/assignment.ts'
import { ClaudeCodeAdapter } from '../../src/adapters/runner/agents/claude-code.ts'
import { CodexAdapter } from '../../src/adapters/runner/agents/codex.ts'
import { PiAdapter } from '../../src/adapters/runner/agents/pi.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { tempDir } from '../support/tmp.ts'

const READY_REPORT = '```superagent-report\n{"status":"ready","summary":"Done"}\n```'

function makeFakeStreamingCli(scriptBody: string, name = 'agent'): string {
  const dir = tempDir('sa-budget-cli-')
  const bin = join(dir, name)
  writeFileSync(bin, `#!/usr/bin/env node\n${scriptBody}\n`)
  chmodSync(bin, 0o755)
  return bin
}

function makeSpec(profileId: string, assignmentId = 'A-budget-1'): AssignmentSpec {
  return {
    assignmentId,
    ticketId: 'T-budget-1',
    shortName: 't-budget-1',
    prompt: 'Do some work',
    context: [],
    profileId,
  }
}

async function runWithRunner(
  runner: Runner,
  spec: AssignmentSpec,
): Promise<{
  outcome: Outcome
  reports: unknown[]
}> {
  const reports: unknown[] = []
  let endedOutcome: Outcome | undefined
  const events: ExecutorEvents = {
    started() {},
    accepted() {},
    report(_id, r) {
      reports.push(r)
    },
    ended(_id, outcome) {
      endedOutcome = outcome
    },
  }
  runner.attach(events)
  runner.launch(spec)
  await runner.idle()
  assert.ok(endedOutcome, 'expected Runner to emit ended outcome')
  return { outcome: endedOutcome, reports }
}

test('ClaudeCodeAdapter emits --max-budget-usd and --max-turns and injects profileEnv without overriding SA_*', async () => {
  const outDir = tempDir('sa-claude-env-')
  const envFile = join(outDir, 'captured.json')
  const bin = makeFakeStreamingCli(
    `
const fs = require('fs');
fs.writeFileSync(${JSON.stringify(envFile)}, JSON.stringify({
  argv: process.argv.slice(2),
  env: {
    CUSTOM_GATEWAY: process.env.CUSTOM_GATEWAY,
    SECRET_TOKEN: process.env.SECRET_TOKEN,
    SA_TICKET: process.env.SA_TICKET,
    SA_ASSIGNMENT: process.env.SA_ASSIGNMENT,
    SA_NAME: process.env.SA_NAME,
    SA_DIR: process.env.SA_DIR,
  },
}));
console.log(JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: ${JSON.stringify(READY_REPORT)}, usage: { input_tokens: 10, output_tokens: 5 }, total_cost_usd: 0.01 }));
`,
    'claude',
  )

  const archiveCalls: Array<{ envNames: string[]; argv: string[] }> = []
  const adapter = new ClaudeCodeAdapter({
    bin,
    maxCostUsd: 5.5,
    maxTurns: 40,
    profileEnv: {
      CUSTOM_GATEWAY: 'https://gateway.internal/v1',
      SECRET_TOKEN: 'super-secret-value-xyz',
      SA_TICKET: 'hijacked-ticket',
      SA_ASSIGNMENT: 'hijacked-assignment',
      SA_NAME: 'hijacked-name',
      SA_DIR: '/tmp/hijacked',
    },
  })

  const workDir = tempDir('sa-work-')
  const handle = await adapter.start({
    ticketId: 'T-real',
    assignmentId: 'A-real',
    shortName: 't-real',
    dir: workDir,
    prompt: 'Hello',
    contextFile: '/dev/null',
    archive: {
      process(info) {
        archiveCalls.push({ envNames: info.envNames, argv: info.argv })
      },
      stdout() {},
      stderr() {},
      exit() {},
    },
  })
  for await (const _ of adapter.events(handle)) {
    // drain
  }

  const captured = JSON.parse(readFileSync(envFile, 'utf8')) as {
    argv: string[]
    env: Record<string, string>
  }
  const budgetIdx = captured.argv.indexOf('--max-budget-usd')
  assert.ok(budgetIdx >= 0, 'expected --max-budget-usd in argv')
  assert.equal(captured.argv[budgetIdx + 1], '5.5')
  const turnsIdx = captured.argv.indexOf('--max-turns')
  assert.ok(turnsIdx >= 0, 'expected --max-turns in argv')
  assert.equal(captured.argv[turnsIdx + 1], '40')

  assert.equal(captured.env.CUSTOM_GATEWAY, 'https://gateway.internal/v1')
  assert.equal(captured.env.SECRET_TOKEN, 'super-secret-value-xyz')
  assert.equal(captured.env.SA_TICKET, 'T-real')
  assert.equal(captured.env.SA_ASSIGNMENT, 'A-real')
  assert.equal(captured.env.SA_NAME, 't-real')
  assert.equal(captured.env.SA_DIR, workDir)

  assert.equal(archiveCalls.length, 1)
  assert.ok(archiveCalls[0].envNames.includes('SECRET_TOKEN'))
  assert.ok(!JSON.stringify(archiveCalls[0]).includes('super-secret-value-xyz'))
})

test('Runner cancels Claude Code run when costUsd exceeds maxCostUsd and preserves final usage', async () => {
  const bin = makeFakeStreamingCli(
    `
console.log(JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-1' }));
console.log(JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: 'still going', modelUsage: { m1: { inputTokens: 1000, outputTokens: 200 } }, total_cost_usd: 2.50 }));
setTimeout(() => {
  console.log(JSON.stringify({ type: 'result', subtype: 'success', is_error: false, result: ${JSON.stringify(READY_REPORT)} }));
}, 5000);
`,
    'claude',
  )

  const profile: ProfileInfo = {
    id: 'claude-budget',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    bin,
    maxCostUsd: 2.0,
  }
  const runner = new Runner({
    workRoot: tempDir('sa-workroot-'),
    agents: { [profile.id]: new ClaudeCodeAdapter({ bin, maxCostUsd: 2.0 }) },
    profiles: [profile],
  })

  const { outcome, reports } = await runWithRunner(runner, makeSpec(profile.id))
  assert.equal(outcome.reason, 'error')
  assert.equal(outcome.kind, 'environment')
  assert.match(outcome.message, /Budget exceeded.*max_cost_usd/)
  assert.equal(outcome.run?.usage?.costUsd, 2.5)
  assert.equal(outcome.run?.usage?.inputTokens, 1000)
  assert.equal(reports.length, 0)
})

test('Runner cancels Codex run when turns exceed maxTurns', async () => {
  const bin = makeFakeStreamingCli(
    `
console.log(JSON.stringify({ type: 'thread.started', thread_id: 'th-1' }));
console.log(JSON.stringify({ type: 'turn.completed', usage: { input_tokens: 100, output_tokens: 50 } }));
console.log(JSON.stringify({ type: 'turn.completed', usage: { input_tokens: 200, output_tokens: 100 } }));
console.log(JSON.stringify({ type: 'turn.completed', usage: { input_tokens: 300, output_tokens: 150 } }));
setTimeout(() => {
  console.log(JSON.stringify({ type: 'item.completed', item: { type: 'agent_message', text: ${JSON.stringify(READY_REPORT)} } }));
}, 5000);
`,
    'codex',
  )

  const profile: ProfileInfo = {
    id: 'codex-turns',
    agent: 'codex',
    provider: { name: 'openai', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    bin,
    maxTurns: 2,
  }
  const runner = new Runner({
    workRoot: tempDir('sa-workroot-'),
    agents: { [profile.id]: new CodexAdapter({ bin }) },
    profiles: [profile],
  })

  const { outcome, reports } = await runWithRunner(runner, makeSpec(profile.id, 'A-codex-1'))
  assert.equal(outcome.reason, 'error')
  assert.equal(outcome.kind, 'environment')
  assert.match(outcome.message, /Budget exceeded.*3 turns exceeded max_turns \(2\)/)
  assert.equal(outcome.run?.usage?.inputTokens, 300)
  assert.equal(reports.length, 0)
})

test('Runner cancels pi run when cumulative costUsd exceeds maxCostUsd across assistant messages', async () => {
  const bin = makeFakeStreamingCli(
    `
console.log(JSON.stringify({ type: 'message_end', message: { role: 'assistant', content: [{ type: 'text', text: 'step 1' }], usage: { input: 500, output: 100, cost: { total: 0.75 } } } }));
console.log(JSON.stringify({ type: 'message_end', message: { role: 'assistant', content: [{ type: 'text', text: 'step 2' }], usage: { input: 500, output: 100, cost: { total: 0.80 } } } }));
setTimeout(() => {
  console.log(JSON.stringify({ type: 'message_end', message: { role: 'assistant', content: [{ type: 'text', text: ${JSON.stringify(READY_REPORT)} }], usage: { input: 100, output: 20, cost: { total: 0.1 } } } }));
}, 5000);
`,
    'pi',
  )

  const profile: ProfileInfo = {
    id: 'pi-budget',
    agent: 'pi',
    provider: { name: 'corp-llm', kind: 'private' },
    satisfies: ['coder.high'],
    bin,
    maxCostUsd: 1.0,
  }
  const runner = new Runner({
    workRoot: tempDir('sa-workroot-'),
    agents: { [profile.id]: new PiAdapter({ bin }) },
    profiles: [profile],
  })

  const { outcome, reports } = await runWithRunner(runner, makeSpec(profile.id, 'A-pi-1'))
  assert.equal(outcome.reason, 'error')
  assert.equal(outcome.kind, 'environment')
  assert.match(outcome.message, /Budget exceeded.*max_cost_usd/)
  assert.ok((outcome.run?.usage?.costUsd ?? 0) > 1.0)
  assert.equal(outcome.run?.usage?.inputTokens, 1000)
  assert.equal(reports.length, 0)
})

test('Runner allows runs within maxCostUsd and maxTurns to complete normally', async () => {
  const bin = makeFakeStreamingCli(
    `
console.log(JSON.stringify({ type: 'message_end', message: { role: 'assistant', content: [{ type: 'text', text: ${JSON.stringify(READY_REPORT)} }], usage: { input: 200, output: 50, cost: { total: 0.50 } } } }));
`,
    'pi',
  )

  const profile: ProfileInfo = {
    id: 'pi-within-budget',
    agent: 'pi',
    provider: { name: 'corp-llm', kind: 'private' },
    satisfies: ['coder.high'],
    bin,
    maxCostUsd: 1.0,
    maxTurns: 1,
  }
  const runner = new Runner({
    workRoot: tempDir('sa-workroot-'),
    agents: { [profile.id]: new PiAdapter({ bin }) },
    profiles: [profile],
  })

  const { outcome, reports } = await runWithRunner(runner, makeSpec(profile.id, 'A-pi-ok'))
  assert.equal(outcome.reason, 'turn_end')
  assert.equal(outcome.run?.usage?.costUsd, 0.5)
  assert.equal(reports.length, 1)
})
