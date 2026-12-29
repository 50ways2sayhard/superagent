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
import { classifyError } from '../../src/adapters/runner/agents/cli-agent.ts'
import { CodexAdapter } from '../../src/adapters/runner/agents/codex.ts'
import { PiAdapter } from '../../src/adapters/runner/agents/pi.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { DatabaseSync } from 'node:sqlite'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import { openHub } from '../../src/hub/hub.ts'
import type { MainSession } from '../../src/hub/session/main-session.ts'
import { defaultClientSources, tempDbPath } from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

const READY_REPORT = '```superagent-report\n{"status":"ready","summary":"Done"}\n```'

function makeFakeStreamingCli(scriptBody: string, name = 'agent'): string {
  const dir = tempDir('sa-budget-cli-')
  const bin = join(dir, name)
  writeFileSync(bin, `#!/usr/bin/env node\n${scriptBody}\n`)
  chmodSync(bin, 0o755)
  return bin
}

function makeSpec(
  profileId: string,
  assignmentId = 'A-budget-1',
  extra: Partial<AssignmentSpec> = {},
): AssignmentSpec {
  return {
    assignmentId,
    ticketId: 'T-budget-1',
    shortName: 't-budget-1',
    prompt: 'Do some work',
    context: [],
    profileId,
    ...extra,
  }
}

async function runWithRunner(
  runner: Runner,
  spec: AssignmentSpec,
): Promise<{
  outcome: Outcome
  reports: unknown[]
  sessionRef?: string
}> {
  const reports: unknown[] = []
  let endedOutcome: Outcome | undefined
  let sessionRef: string | undefined
  const events: ExecutorEvents = {
    started(_id, ref) {
      if (ref) sessionRef = ref
    },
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
  return { outcome: endedOutcome, reports, sessionRef }
}

test('ClaudeCodeAdapter emits --max-budget-usd and --max-turns and filters blocked profileEnv keys at runtime', async () => {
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
    SA_TOKEN: process.env.SA_TOKEN,
    SA_DB: process.env.SA_DB,
    CLAUDECODE: process.env.CLAUDECODE,
    SUPERAGENT_CONFIG: process.env.SUPERAGENT_CONFIG,
    LD_PRELOAD: process.env.LD_PRELOAD,
    DYLD_INSERT_LIBRARIES: process.env.DYLD_INSERT_LIBRARIES,
    NODE_OPTIONS: process.env.NODE_OPTIONS,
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
      SA_TOKEN: 'hijacked-token',
      SA_DB: '/tmp/hijacked.db',
      CLAUDECODE: '1',
      SUPERAGENT_CONFIG: '/tmp/evil.yaml',
      LD_PRELOAD: '/tmp/evil.so',
      DYLD_INSERT_LIBRARIES: '/tmp/evil.dylib',
      NODE_OPTIONS: '--require /tmp/evil.js',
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
    env: Record<string, string | undefined>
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
  // Defense-in-depth: blocked keys must never reach child env.
  assert.equal(captured.env.SA_TOKEN, undefined)
  assert.equal(captured.env.SA_DB, undefined)
  assert.equal(captured.env.CLAUDECODE, undefined)
  assert.equal(captured.env.SUPERAGENT_CONFIG, undefined)
  assert.equal(captured.env.LD_PRELOAD, undefined)
  assert.equal(captured.env.DYLD_INSERT_LIBRARIES, undefined)
  assert.equal(captured.env.NODE_OPTIONS, undefined)

  assert.equal(archiveCalls.length, 1)
  assert.ok(archiveCalls[0].envNames.includes('SECRET_TOKEN'))
  assert.ok(!JSON.stringify(archiveCalls[0]).includes('super-secret-value-xyz'))
})

test('ClaudeCodeAdapter handles native error_max_budget_usd and error_max_turns without repair loops or transient retries', async () => {
  for (const scenario of [
    { subtype: 'error_max_budget_usd', isError: false, expectMatch: /max-budget-usd|Budget/i },
    { subtype: 'error_max_budget_usd', isError: true, expectMatch: /max-budget-usd|Budget/i },
    { subtype: 'error_max_turns', isError: false, expectMatch: /max-turns|Budget/i },
    { subtype: 'error_max_turns', isError: true, expectMatch: /max-turns|Budget/i },
  ]) {
    const outDir = tempDir('sa-claude-native-limit-')
    const countFile = join(outDir, 'invocations.txt')
    const bin = makeFakeStreamingCli(
      `
const fs = require('fs');
fs.appendFileSync(${JSON.stringify(countFile)}, '1\\n');
console.log(JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-native-1' }));
console.log(JSON.stringify({
  type: 'result',
  subtype: ${JSON.stringify(scenario.subtype)},
  is_error: ${JSON.stringify(scenario.isError)},
  num_turns: 4,
  result: '',
  modelUsage: { 'claude-sonnet': { inputTokens: 1200, outputTokens: 300 } },
  total_cost_usd: 1.85,
}));
`,
      'claude',
    )

    const profile: ProfileInfo = {
      id: 'claude-native-limit',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      bin,
      maxCostUsd: 2.0,
      maxTurns: 4,
    }
    const runner = new Runner({
      workRoot: tempDir('sa-workroot-'),
      agents: { [profile.id]: new ClaudeCodeAdapter({ bin, maxCostUsd: 2.0, maxTurns: 4 }) },
      profiles: [profile],
    })

    const { outcome, reports } = await runWithRunner(runner, makeSpec(profile.id, 'A-native-1'))
    assert.equal(outcome.reason, 'error')
    assert.equal(outcome.kind, 'environment', `expected environment error for ${scenario.subtype}`)
    assert.match(outcome.message, scenario.expectMatch)
    // Usage must still be preserved even when is_error is true.
    assert.equal(outcome.run?.usage?.costUsd, 1.85)
    assert.equal(outcome.run?.usage?.inputTokens, 1200)
    assert.equal(reports.length, 0)
    // Must never spawn REPAIR_PROMPT turns.
    assert.equal(readFileSync(countFile, 'utf8').trim().split('\n').length, 1)
    assert.equal(outcome.run?.repairs, 0)
  }
})

test('Runner fails Claude Code run cleanly when single result exceeds maxCostUsd and never delivers report', async () => {
  // Real `claude -p --output-format stream-json` emits a single `result` frame at exit.
  const bin = makeFakeStreamingCli(
    `
console.log(JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-1' }));
console.log(JSON.stringify({
  type: 'result',
  subtype: 'success',
  is_error: false,
  num_turns: 2,
  result: ${JSON.stringify(READY_REPORT)},
  modelUsage: { m1: { inputTokens: 1000, outputTokens: 200 } },
  total_cost_usd: 2.50,
}));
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
  assert.ok((outcome.run?.exitCodes.length ?? 0) > 0, 'exitCodes should be captured')
  assert.equal(reports.length, 0)
})

test('Runner subtracts prior cumulative session cost baseline on resumed Claude Code sessions', async () => {
  const outDir = tempDir('sa-claude-resume-cost-')
  const stepFile = join(outDir, 'step.txt')
  writeFileSync(stepFile, '0')
  const bin = makeFakeStreamingCli(
    `
const fs = require('fs');
const step = Number(fs.readFileSync(${JSON.stringify(stepFile)}, 'utf8')) + 1;
fs.writeFileSync(${JSON.stringify(stepFile)}, String(step));
// Cumulative session total_cost_usd grows: run 1 = $1.50, run 2 = $2.80 (delta $1.30 <= $2.00), run 3 = $5.10 (delta $2.30 > $2.00).
const totals = { 1: 1.50, 2: 2.80, 3: 5.10 };
console.log(JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-resumed-1' }));
console.log(JSON.stringify({
  type: 'result',
  subtype: 'success',
  is_error: false,
  num_turns: 1,
  result: ${JSON.stringify(READY_REPORT)},
  modelUsage: { m1: { inputTokens: step * 1000, outputTokens: step * 200 } },
  total_cost_usd: totals[step],
}));
`,
    'claude',
  )

  const profile: ProfileInfo = {
    id: 'claude-resumed',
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

  // Run 1: $1.50 <= $2.00 -> succeeds.
  const r1 = await runWithRunner(runner, makeSpec(profile.id, 'A-res-1'))
  assert.equal(r1.outcome.reason, 'turn_end')
  assert.equal(r1.reports.length, 1)
  assert.equal(r1.sessionRef, 's-resumed-1')

  // Run 2 (resumed): cumulative $2.80, per-run delta $1.30 <= $2.00 -> succeeds!
  const r2 = await runWithRunner(
    runner,
    makeSpec(profile.id, 'A-res-2', { resumeRef: 's-resumed-1' }),
  )
  assert.equal(r2.outcome.reason, 'turn_end')
  assert.equal(r2.reports.length, 1)
  assert.equal(r2.outcome.run?.usage?.costUsd, 2.8)

  // Run 3 (resumed): cumulative $5.10, per-run delta $2.30 > $2.00 -> fails!
  const r3 = await runWithRunner(
    runner,
    makeSpec(profile.id, 'A-res-3', { resumeRef: 's-resumed-1' }),
  )
  assert.equal(r3.outcome.reason, 'error')
  assert.equal(r3.outcome.kind, 'environment')
  assert.match(r3.outcome.message, /Budget exceeded.*\$2\.3000 exceeded max_cost_usd/)
  assert.equal(r3.reports.length, 0)
})

test('Runner excludes formatting-only REPAIR_PROMPT turns from maxTurns', async () => {
  const outDir = tempDir('sa-repair-turns-')
  const stepFile = join(outDir, 'step.txt')
  writeFileSync(stepFile, '0')
  const bin = makeFakeStreamingCli(
    `
const fs = require('fs');
const step = Number(fs.readFileSync(${JSON.stringify(stepFile)}, 'utf8')) + 1;
fs.writeFileSync(${JSON.stringify(stepFile)}, String(step));
console.log(JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-repair-1' }));
if (step === 1) {
  // Work turn finishes within maxTurns (1) but forgot superagent-report block.
  console.log(JSON.stringify({
    type: 'result',
    subtype: 'success',
    is_error: false,
    num_turns: 1,
    result: 'I finished the work but forgot the report block.',
    modelUsage: { m1: { inputTokens: 500, outputTokens: 100 } },
    total_cost_usd: 0.25,
  }));
} else {
  // REPAIR_PROMPT turn outputs the formatted report.
  console.log(JSON.stringify({
    type: 'result',
    subtype: 'success',
    is_error: false,
    num_turns: 1,
    result: ${JSON.stringify(READY_REPORT)},
    modelUsage: { m1: { inputTokens: 600, outputTokens: 120 } },
    total_cost_usd: 0.30,
  }));
}
`,
    'claude',
  )

  const profile: ProfileInfo = {
    id: 'claude-repair-ok',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    bin,
    maxTurns: 1,
  }
  const runner = new Runner({
    workRoot: tempDir('sa-workroot-'),
    agents: { [profile.id]: new ClaudeCodeAdapter({ bin, maxTurns: 1 }) },
    profiles: [profile],
  })

  const { outcome, reports } = await runWithRunner(runner, makeSpec(profile.id, 'A-repair-1'))
  assert.equal(outcome.reason, 'turn_end')
  assert.equal(reports.length, 1)
  assert.equal(outcome.run?.repairs, 1)
})

test('Runner cancels Codex run before turn maxTurns+1 completes and captures exitCodes', async () => {
  const bin = makeFakeStreamingCli(
    `
console.log(JSON.stringify({ type: 'thread.started', thread_id: 'th-1' }));
console.log(JSON.stringify({ type: 'turn.completed', usage: { input_tokens: 100, output_tokens: 50 } }));
console.log(JSON.stringify({ type: 'turn.completed', usage: { input_tokens: 200, output_tokens: 100 } }));
// Starting turn 3 (tool call after 2 completed turns) must cancel immediately before turn 3 bills.
console.log(JSON.stringify({ type: 'item.started', item: { id: 'c-3', type: 'command_execution', command: 'echo turn3' } }));
setTimeout(() => {
  console.log(JSON.stringify({ type: 'turn.completed', usage: { input_tokens: 999, output_tokens: 999 } }));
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
  // Cancelled BEFORE turn 3 completed (inputTokens stayed at 200, not 999).
  assert.equal(outcome.run?.usage?.inputTokens, 200)
  assert.ok((outcome.run?.exitCodes.length ?? 0) > 0, 'exitCodes should be recorded on cancel')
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
  assert.ok((outcome.run?.exitCodes.length ?? 0) > 0, 'exitCodes should be recorded on cancel')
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

test('Runner handles cold restart on resumed Claude sessions via priorSessionCostUsd or safe fallback, and uses true LRU eviction', async () => {
  const outDir = tempDir('sa-claude-cold-restart-')
  const stepFile = join(outDir, 'step.txt')
  writeFileSync(stepFile, '0')
  const bin = makeFakeStreamingCli(
    `
const fs = require('fs');
const step = Number(fs.readFileSync(${JSON.stringify(stepFile)}, 'utf8')) + 1;
fs.writeFileSync(${JSON.stringify(stepFile)}, String(step));
// Step 1 (cold restart with priorSessionCostUsd=2.50): cumulative $2.55 -> delta $0.05 <= $2.00 -> succeeds.
// Step 2 (follow-up on same cold runner): cumulative $4.80 -> delta $2.25 > $2.00 -> fails.
// Step 3 (cold restart WITHOUT priorSessionCostUsd): cumulative $2.55 -> no baseline, does not falsely fail; seeds baseline $2.55.
// Step 4 (next follow-up after step 3): cumulative $4.80 -> delta $2.25 > $2.00 -> fails.
const totals = { 1: 2.55, 2: 4.80, 3: 2.55, 4: 4.80 };
console.log(JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-cold-1' }));
console.log(JSON.stringify({
  type: 'result',
  subtype: 'success',
  is_error: false,
  num_turns: 1,
  result: ${JSON.stringify(READY_REPORT)},
  modelUsage: { m1: { inputTokens: 1000, outputTokens: 200 } },
  total_cost_usd: totals[step],
}));
`,
    'claude',
  )

  const profile: ProfileInfo = {
    id: 'claude-cold',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    bin,
    maxCostUsd: 2.0,
  }

  // Cold Runner #1: seeded via Hub-persisted priorSessionCostUsd = 2.50.
  const coldRunner1 = new Runner({
    workRoot: tempDir('sa-workroot-cold1-'),
    agents: { [profile.id]: new ClaudeCodeAdapter({ bin, maxCostUsd: 2.0 }) },
    profiles: [profile],
  })
  const r1 = await runWithRunner(
    coldRunner1,
    makeSpec(profile.id, 'A-cold-1', { resumeRef: 's-cold-1', priorSessionCostUsd: 2.5 }),
  )
  assert.equal(r1.outcome.reason, 'turn_end')
  assert.equal(r1.reports.length, 1)

  const r2 = await runWithRunner(
    coldRunner1,
    makeSpec(profile.id, 'A-cold-2', { resumeRef: 's-cold-1' }),
  )
  assert.equal(r2.outcome.reason, 'error')
  assert.equal(r2.outcome.kind, 'environment')
  assert.match(r2.outcome.message, /Budget exceeded.*\$2\.2500 exceeded max_cost_usd/)
  assert.equal(r2.reports.length, 0)

  // Cold Runner #2: no in-memory baseline and no priorSessionCostUsd -> must not falsely fail valid follow-up.
  const coldRunner2 = new Runner({
    workRoot: tempDir('sa-workroot-cold2-'),
    agents: { [profile.id]: new ClaudeCodeAdapter({ bin, maxCostUsd: 2.0 }) },
    profiles: [profile],
  })
  const r3 = await runWithRunner(
    coldRunner2,
    makeSpec(profile.id, 'A-cold-3', { resumeRef: 's-cold-1' }),
  )
  assert.equal(r3.outcome.reason, 'turn_end')
  assert.equal(r3.reports.length, 1)

  // Subsequent follow-up on coldRunner2 now has baseline 2.55 and catches delta 2.25 > 2.00.
  const r4 = await runWithRunner(
    coldRunner2,
    makeSpec(profile.id, 'A-cold-4', { resumeRef: 's-cold-1' }),
  )
  assert.equal(r4.outcome.reason, 'error')
  assert.equal(r4.outcome.kind, 'environment')
  assert.match(r4.outcome.message, /Budget exceeded.*\$2\.2500 exceeded max_cost_usd/)
  assert.equal(r4.reports.length, 0)

  // True LRU check: updating an existing key moves it to most-recently-used so it is not evicted first.
  const lruRunner = coldRunner2 as unknown as {
    sessionCostBaselines: Map<string, number>
    recordSessionCostBaseline: (ref: string, cost: number) => void
  }
  lruRunner.sessionCostBaselines.clear()
  lruRunner.recordSessionCostBaseline('active-session', 1.0)
  for (let i = 0; i < 499; i++) {
    lruRunner.recordSessionCostBaseline(`other-${i}`, 0.1)
  }
  // Refresh active-session before adding 1 more session that triggers eviction at size > 500.
  lruRunner.recordSessionCostBaseline('active-session', 1.25)
  lruRunner.recordSessionCostBaseline('other-500', 0.1)
  assert.equal(lruRunner.sessionCostBaselines.size, 500)
  assert.equal(lruRunner.sessionCostBaselines.get('active-session'), 1.25)
  assert.equal(lruRunner.sessionCostBaselines.has('other-0'), false)
})

test('classifyError prioritizes budget/turn limit patterns over quota', () => {
  const budgetLimitReached = classifyError('Budget limit reached')
  assert.equal(budgetLimitReached.kind, 'environment')

  const reachedMaxBudget = classifyError('Reached maximum budget ($2.00)')
  assert.equal(reachedMaxBudget.kind, 'environment')

  const reachedMaxTurns = classifyError('Reached max turns (10)')
  assert.equal(reachedMaxTurns.kind, 'environment')

  const realQuota = classifyError('Usage limit reached|1700000000')
  assert.equal(realQuota.kind, 'quota')
  assert.equal(realQuota.retryAt, 1700000000 * 1000)
})

test('Hub does not schedule retries when a ClaudeCodeAdapter worker run hits max_budget_usd', async (t) => {
  const countFile = join(tempDir('sa-hub-budget-count-'), 'launches.txt')
  writeFileSync(countFile, '')
  const bin = makeFakeStreamingCli(
    `
const fs = require('fs');
fs.appendFileSync(${JSON.stringify(countFile)}, '1\\n');
console.log(JSON.stringify({ type: 'system', subtype: 'init', session_id: 's-hub-budget-1' }));
console.log(JSON.stringify({
  type: 'result',
  subtype: 'error_max_budget_usd',
  is_error: false,
  num_turns: 3,
  result: '',
  modelUsage: { m1: { inputTokens: 1200, outputTokens: 300 } },
  total_cost_usd: 2.50,
}));
`,
    'claude',
  )
  const dbPath = tempDbPath()
  const workRoot = tempDir('sa-hub-budget-')
  const profile: ProfileInfo = {
    id: 'default',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    capabilities: ['tools:write'],
    model: 'claude-sonnet-4-5',
    satisfies: ['coder.high'],
    bin,
    maxCostUsd: 2.0,
  }
  const runner = new Runner({
    workRoot,
    agents: { [profile.id]: new ClaudeCodeAdapter({ bin, maxCostUsd: 2.0 }) },
    profiles: [profile],
  })
  let engineRef: Parameters<NonNullable<MainSession['bind']>>[0] | undefined
  const session: MainSession = {
    bind(e) {
      engineRef = e
    },
    async route(candidates) {
      const decisions = candidates.map((c) => ({
        triggerId: c.triggerId,
        decision: 'accept' as const,
      }))
      engineRef?.route(decisions)
      return decisions
    },
  }
  const hub = openHub({
    dbPath,
    clientSources: defaultClientSources(),
    allowlist: ['alice'],
    sources: [],
    mainSession: session,
    executor: runner,
  })
  const db = new DatabaseSync(dbPath)
  t.after(async () => {
    db.close()
    await hub.close()
  })

  const ev: GuiEvent = {
    source: 'gui',
    kind: 'instruct',
    requestId: 'budget-no-retry-1',
    login: 'alice',
    text: 'Run expensive task',
  }
  hub.receive(ev)
  await hub.drain()
  await runner.idle()
  await hub.drain()

  const launches = readFileSync(countFile, 'utf8').trim().split('\n').filter(Boolean).length
  assert.equal(launches, 1, 'budget-exceeded Claude run must not trigger retries')
  const retryEffects = db.prepare("SELECT * FROM effect WHERE kind = 'retry'").all()
  assert.equal(
    retryEffects.length,
    0,
    'Hub must not enqueue retry effects for budget-exceeded runs',
  )
})
