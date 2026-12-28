// Tests for P5: global & per-profile worker slot pool (FIFO queue, spillover, waiting-for-human
// slot release, drain({ untilRunning }) compatibility), silent `[stalled]` tracking (repeated
// errors + silent running sweep + L0 Brief/State Delta visibility + auto-clear), Router
// `first-lookup` soft guard & `round-budget` warning, and YAML validation.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { DEFAULT_SETTINGS, DEFAULT_TIMING } from '../../src/config/defaults.ts'
import { loadHubConfig } from '../../src/config/hub.ts'
import { loadRunnerConfigFile } from '../../src/config/workers.ts'
import { openHub } from '../../src/hub/hub.ts'
import {
  MAIN_SESSION_BASELINE_KEY,
  buildL0Brief,
  commitBriefBaseline,
  prepareBriefSnapshot,
  prepareStateDelta,
} from '../../src/hub/inspect/brief.ts'
import { sweepStalledTickets } from '../../src/hub/engine/stall.ts'
import { openStore } from '../../src/hub/store/db.ts'
import { getStateJson } from '../../src/hub/repos/kv.ts'
import {
  ROUTER_FIRST_LOOKUP_MARKER,
  ROUTER_ROUND_BUDGET_MARKER,
  createRouterDispatchGuard,
} from '../../src/adapters/sessions/shared/dispatch-guard.ts'
import { orchestratorExtension } from '../../src/adapters/sessions/main/tools.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import type {
  AgentAdapter,
  AgentEvent,
  AssignmentContext,
  SessionHandle,
} from '../../src/adapters/runner/agents/adapter.ts'
import type { GuiEvent } from '../../src/adapters/sources/gui.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'
import {
  AcceptAllMainSession,
  ScriptedAgent,
  defaultClientSources,
  tempDbPath,
} from '../support/fakes.ts'
import { tempDir } from '../support/tmp.ts'

function guiMsg(id: string, text: string): GuiEvent {
  return {
    source: 'gui',
    kind: 'instruct',
    requestId: id,
    login: 'alice',
    text,
    thread: `gui:${id}`,
  }
}

function readPromptTag(ctx: AssignmentContext): string {
  if (!ctx.contextFile) return ctx.prompt
  try {
    return readFileSync(ctx.contextFile, 'utf8')
  } catch {
    return ctx.prompt
  }
}

class GatedAgent implements AgentAdapter {
  kind = 'fake'
  launchedTags: string[] = []
  gates = new Map<string, () => void>()
  modes = new Map<string, 'ready' | 'waiting-then-hold'>()
  private holdGates = new Map<string, () => void>()

  async start(ctx: AssignmentContext): Promise<SessionHandle> {
    const raw = readPromptTag(ctx)
    const match = /TASK-(\d+|W\d+)/.exec(raw)
    const tag = match?.[0] ?? `unknown-${this.launchedTags.length + 1}`
    this.launchedTags.push(tag)
    return { ref: `sess-${tag}`, tag }
  }

  async *events(h: SessionHandle): AsyncIterable<AgentEvent> {
    const tag = String(h.tag)
    yield { type: 'text', text: `started ${tag}` }
    const mode = this.modes.get(tag) ?? 'ready'
    if (mode === 'waiting-then-hold') {
      yield { type: 'report', status: 'waiting', summary: `Need input for ${tag}` }
      await new Promise<void>((r) => this.holdGates.set(tag, r))
      return
    }
    await new Promise<void>((r) => this.gates.set(tag, r))
    yield { type: 'report', status: 'ready', summary: `Finished ${tag}` }
  }

  release(tag: string) {
    this.gates.get(tag)?.()
    this.gates.delete(tag)
    this.holdGates.get(tag)?.()
    this.holdGates.delete(tag)
  }

  async cancel(h: SessionHandle): Promise<void> {
    this.release(String(h.tag))
  }
}

async function waitUntil(pred: () => boolean, label: string) {
  const deadline = Date.now() + 2000
  while (!pred()) {
    if (Date.now() > deadline) throw new Error(`timed out waiting for ${label}`)
    await new Promise((r) => setTimeout(r, 10))
  }
}

test('P5: global maxConcurrentWorkers queues FIFO, returns from drain(untilRunning), and wakes in order', async (t) => {
  const dbPath = tempDbPath()
  const agent = new GatedAgent()
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: `${dbPath}.work` }),
    timing: { maxConcurrentWorkers: 1 },
  })
  t.after(async () => {
    for (const tag of ['TASK-1', 'TASK-2', 'TASK-3']) agent.release(tag)
    await hub.close()
  })

  hub.receive(guiMsg('s1', 'do TASK-1'))
  hub.receive(guiMsg('s2', 'do TASK-2'))
  hub.receive(guiMsg('s3', 'do TASK-3'))
  await hub.drain({ untilRunning: true })

  await waitUntil(() => agent.launchedTags.length === 1, 'TASK-1 launch')
  assert.deepEqual(agent.launchedTags, ['TASK-1'])

  const ro = new DatabaseSync(dbPath, { readOnly: true })
  try {
    const queued = ro
      .prepare("SELECT kind FROM journal WHERE kind = 'assignment.slot_queued'")
      .all() as { kind: string }[]
    assert.equal(queued.length, 2, 'TASK-2 and TASK-3 must be queued by global slot limit')
  } finally {
    ro.close()
  }

  // Finish TASK-1 -> TASK-2 launches before TASK-3 (strict FIFO).
  agent.release('TASK-1')
  await waitUntil(() => agent.launchedTags.length === 2, 'TASK-2 launch')
  await hub.drain({ untilRunning: true })
  assert.deepEqual(agent.launchedTags, ['TASK-1', 'TASK-2'])

  agent.release('TASK-2')
  await waitUntil(() => agent.launchedTags.length === 3, 'TASK-3 launch')
  assert.deepEqual(agent.launchedTags, ['TASK-1', 'TASK-2', 'TASK-3'])

  agent.release('TASK-3')
  await hub.drain()
})

test('P5: waiting-for-human report releases worker slot immediately before process exits', async (t) => {
  const dbPath = tempDbPath()
  const agent = new GatedAgent()
  agent.modes.set('TASK-W1', 'waiting-then-hold')
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: `${dbPath}.work` }),
    timing: { maxConcurrentWorkers: 1 },
  })
  t.after(async () => {
    agent.release('TASK-W1')
    agent.release('TASK-2')
    await hub.close()
  })

  hub.receive(guiMsg('w1', 'do TASK-W1'))
  hub.receive(guiMsg('w2', 'do TASK-2'))
  await hub.drain({ untilRunning: true })

  // TASK-W1 reported waiting while still held open; its slot MUST release so TASK-2 starts immediately.
  await waitUntil(
    () => agent.launchedTags.includes('TASK-2'),
    'TASK-2 launch after TASK-W1 waiting',
  )
  assert.deepEqual(agent.launchedTags, ['TASK-W1', 'TASK-2'])

  agent.release('TASK-W1')
  agent.release('TASK-2')
  await hub.drain()
})

test('P5: per-profile maxConcurrent spills over across matching profiles and config validates bounds', async (t) => {
  const dbPath = tempDbPath()
  const agentA1 = new GatedAgent()
  const agentA2 = new GatedAgent()
  const agentB = new GatedAgent()
  const profiles: ProfileInfo[] = [
    {
      id: 'prof-a1',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      maxConcurrent: 1,
    },
    {
      id: 'prof-a2',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
      maxConcurrent: 1,
    },
    {
      id: 'prof-b',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['coder.fast'],
      capabilities: ['tools:write'],
      maxConcurrent: 1,
    },
  ]
  const runner = new Runner({
    agents: { 'prof-a1': agentA1, 'prof-a2': agentA2, 'prof-b': agentB },
    profiles,
    workRoot: `${dbPath}.work`,
  })
  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: runner,
    settings: { ...DEFAULT_SETTINGS, defaultClass: 'coder.high' },
  })
  t.after(async () => {
    for (const tag of ['TASK-1', 'TASK-2', 'TASK-3']) {
      agentA1.release(tag)
      agentA2.release(tag)
      agentB.release(tag)
    }
    await hub.close()
  })

  // Launch 3 coder.high tasks: prof-a1 takes #1, prof-a2 takes #2 (spillover), #3 queues under profile_limit.
  hub.receive(guiMsg('p1', 'do TASK-1'))
  hub.receive(guiMsg('p2', 'do TASK-2'))
  hub.receive(guiMsg('p3', 'do TASK-3'))
  await hub.drain({ untilRunning: true })

  await waitUntil(
    () => agentA1.launchedTags.length === 1 && agentA2.launchedTags.length === 1,
    'spillover to prof-a2',
  )
  assert.equal(agentA1.launchedTags.length, 1)
  assert.equal(agentA2.launchedTags.length, 1)

  // Release TASK-1 -> TASK-3 wakes on prof-a1.
  agentA1.release('TASK-1')
  await waitUntil(() => agentA1.launchedTags.length === 2, 'TASK-3 wakes after prof-a1 frees')
  agentA1.release('TASK-3')
  agentA2.release('TASK-2')
  await hub.drain()

  // Config validation for workers.yaml `max_concurrent` and hub.yaml timing keys.
  const dir = tempDir('sa-p5-cfg-')
  const wPath = (yaml: string) => {
    const p = join(dir, `w-${Math.random().toString(36).slice(2)}.yaml`)
    writeFileSync(p, yaml)
    return p
  }
  const loaded = loadRunnerConfigFile(
    wPath(
      'profiles:\n  - id: p1\n    agent: claude_code\n    satisfies: [coder.high]\n    max_concurrent: 2\n',
    ),
  )
  assert.equal(loaded.profiles[0]!.maxConcurrent, 2)
  assert.throws(
    () =>
      loadRunnerConfigFile(
        wPath(
          'profiles:\n  - id: p1\n    agent: claude_code\n    satisfies: [coder.high]\n    max_concurrent: 0\n',
        ),
      ),
    /max_concurrent/,
  )
  const hPath = (yaml: string) => {
    const p = join(dir, `h-${Math.random().toString(36).slice(2)}.yaml`)
    writeFileSync(p, `admin:\n  login: alice\n${yaml}`)
    return p
  }
  const hCfg = loadHubConfig(
    hPath('timing:\n  max_concurrent_workers: 4\n  stall_repeat_error_count: 2\n'),
    {},
  )
  assert.equal(hCfg.timing?.maxConcurrentWorkers, 4)
  assert.equal(hCfg.timing?.stallRepeatErrorCount, 2)
  assert.throws(
    () => loadHubConfig(hPath('timing:\n  max_concurrent_workers: -1\n'), {}),
    /max_concurrent_workers/,
  )
  assert.throws(
    () => loadHubConfig(hPath('timing:\n  stall_repeat_error_count: 1.5\n'), {}),
    /stall_repeat_error_count/,
  )
})

test('P5: repeated errors and silent running mark [stalled] silently in Brief & State Delta and clear on progress', async (t) => {
  const dbPath = tempDbPath()
  let now = 1_700_000_000_000
  let failMode = true
  const agent = new ScriptedAgent(() => {
    if (failMode) {
      return [
        { type: 'error', message: 'gateway timeout after 5000ms req=12345', kind: 'transient' },
      ]
    }
    return [{ type: 'report', status: 'ready', summary: 'recovered cleanly' }]
  })

  const hub = openHub({
    clientSources: defaultClientSources(),
    dbPath,
    allowlist: ['alice'],
    sources: [],
    mainSession: new AcceptAllMainSession(),
    executor: new Runner({ agent, workRoot: `${dbPath}.work` }),
    timing: {
      retryBaseMs: 1_000,
      retryMaxMs: 1_000,
      stallRepeatErrorCount: 3,
      silentAfterMs: 30 * 60_000,
    },
    now: () => now,
  })
  t.after(() => hub.close())

  // Seed baseline before the ticket stalls.
  const rw = openStore(dbPath)
  const bCtx = { db: rw, now: () => now, roles: [], projects: [] }
  commitBriefBaseline(
    bCtx,
    MAIN_SESSION_BASELINE_KEY,
    prepareBriefSnapshot(bCtx, MAIN_SESSION_BASELINE_KEY),
  )

  hub.receive(guiMsg('st-1', 'flaky job'))
  await hub.drain()
  const tid = hub.tickets()[0]!.id

  // Drive through 3 identical normalized errors (digits differ, signature matches).
  for (let i = 0; i < 2; i++) {
    now += 2_000
    await hub.drain()
  }

  const stalled = getStateJson<{ reason: string; count: number }>(rw, `ticket_stalled:${tid}`)
  assert.equal(stalled?.reason, 'repeated_error')
  assert.equal(stalled?.count, 3)

  // Brief & State Delta both carry [stalled:repeated_error]; zero outbox spam added for stall.
  const brief = buildL0Brief(bCtx)
  assert.ok(
    brief.includes(`[stalled:repeated_error]`),
    `expected [stalled:repeated_error] in brief:\n${brief}`,
  )
  const delta = prepareStateDelta(bCtx, MAIN_SESSION_BASELINE_KEY)
  assert.ok(delta && delta.text.includes(`[stalled:repeated_error]`))

  const outboxRows = rw.prepare('SELECT body FROM outbox WHERE ticket_id = ?').all(tid) as {
    body: string
  }[]
  assert.equal(
    outboxRows.some((r) => /stalled/i.test(r.body)),
    false,
    'stall tag must stay silent without outbox spam',
  )

  // Next retry succeeds -> clears [stalled] and journals ticket.unstalled.
  failMode = false
  now += 2_000
  await hub.drain()
  assert.equal(getStateJson(rw, `ticket_stalled:${tid}`), undefined)
  const unstalled = rw
    .prepare("SELECT kind FROM journal WHERE kind = 'ticket.unstalled' AND ticket_id = ?")
    .all(tid)
  assert.ok(unstalled.length >= 1)

  // Test sweepStalledTickets no_progress detection.
  const sDb = openStore(tempDbPath())
  try {
    sDb
      .prepare(
        "INSERT INTO ticket (id, short_name, mandate, channel, placement, created_at) VALUES ('T-SILENT', 'silent', '{}', '{}', ?, ?)",
      )
      .run(JSON.stringify({ initiator: 'alice' }), now)
    sDb
      .prepare(
        "INSERT INTO assignment (id, ticket_id, status, role, prompt, context, created_at) VALUES ('A-S1', 'T-SILENT', 'running', 'work', '', '[]', ?)",
      )
      .run(now)
    const sCtx = {
      db: sDb,
      now: () => now + 31 * 60_000,
      allowlist: ['alice'],
      roles: [],
      projects: [],
      rules: [],
      policyVersion: 'v1',
      settings: DEFAULT_SETTINGS,
      timing: { ...DEFAULT_TIMING, silentAfterMs: 30 * 60_000 },
      sources: new Map(),
      mainSession: { route: async () => [] },
      executor: {
        profiles: [],
        attach() {},
        launch() {},
        cancel() {},
        busy: () => false,
        idle: async () => {},
        close: async () => {},
      },
    }
    assert.equal(sweepStalledTickets(sCtx), 1)
    const info = getStateJson<{ reason: string }>(sDb, 'ticket_stalled:T-SILENT')
    assert.equal(info?.reason, 'no_progress')
  } finally {
    sDb.close()
  }
  rw.close()
})

test('P5: Router dispatch-guard soft-blocks first bash after eval and warns once on round budget', async () => {
  // Unit check of guard state machine.
  const g = createRouterDispatchGuard({ roundBudgetWarn: 3 })
  assert.equal(g.checkBeforeBash().verdict, 'allow', 'before eval, standalone bash is unaffected')
  g.noteEval('tr-1')
  const first = g.checkBeforeBash()
  assert.equal(first.verdict, 'block')
  if (first.verdict === 'block') assert.ok(first.message.includes(ROUTER_FIRST_LOOKUP_MARKER))
  assert.equal(g.checkBeforeBash().verdict, 'bypass')
  assert.equal(g.noteAfterTool(false), null)
  assert.equal(g.noteAfterTool(false), null)
  const warn = g.noteAfterTool(false)
  assert.ok(warn && warn.message.includes(ROUTER_ROUND_BUDGET_MARKER))
  assert.equal(g.noteAfterTool(false), null, 'round-budget warning fires at most once per turn')
  g.resetTurn()
  assert.equal(g.checkBeforeBash().verdict, 'allow')

  // Integration check through orchestratorExtension tools & hooks.
  const guardEvents: { kind: string; reason: string }[] = []
  const ext = orchestratorExtension(
    {
      evalContext: (triggerId: string) => ({ triggerId, text: 'hi' }),
      route: (ds: { triggerId: string }[]) => ({
        applied: ds.map((d) => d.triggerId),
        deduped: [],
        rejected: [],
      }),
      reply: () => ({ id: 'r1', deduped: false }),
      reportContext: () => ({ error: 'none' }),
      deliver: () => ({ delivered: true }),
      decisionFor: () => undefined,
      recordGuardEvent: (kind: string, meta: { reason: string }) => {
        guardEvents.push({ kind, reason: meta.reason })
      },
    } as never,
    { dispatchGuard: { roundBudgetWarn: 2 } },
  ) as unknown as {
    tools: { name: string; execute: (args: Record<string, unknown>) => Promise<unknown> }[]
    hooks: {
      handlers: {
        beforeTool?: (call: {
          name: string
          arguments: Record<string, unknown>
        }) => { block?: string } | undefined
        afterTool?: (
          call: { name: string; arguments: Record<string, unknown> },
          result: { output: { type: string; text: string }[] },
        ) => { output: { type: string; text: string }[] } | undefined
        afterRun?: () => void
      }
    }[]
  }

  const evalTool = ext.tools.find((tool) => tool.name === 'eval')!
  const toolHook = ext.hooks.find((h) => typeof h.handlers.beforeTool === 'function')!.handlers
  const genHook = ext.hooks.find((h) => typeof h.handlers.afterRun === 'function')!.handlers

  // Before eval: normal bash is allowed.
  assert.equal(toolHook.beforeTool!({ name: 'bash', arguments: { command: 'echo ok' } }), undefined)

  // After eval: 1st bash is soft-blocked, 2nd retry bypasses.
  await evalTool.execute({ triggerId: 'tr-dg-1' })
  const blocked = toolHook.beforeTool!({ name: 'bash', arguments: { command: 'echo ok' } })
  assert.ok(blocked?.block?.includes(ROUTER_FIRST_LOOKUP_MARKER))
  assert.equal(toolHook.beforeTool!({ name: 'bash', arguments: { command: 'echo ok' } }), undefined)

  // Round budget warns once via afterTool and resets on afterRun.
  assert.equal(
    toolHook.afterTool!(
      { name: 'eval', arguments: {} },
      { output: [{ type: 'text', text: '{}' }] },
    ),
    undefined,
  )
  const warned = toolHook.afterTool!(
    { name: 'read_message', arguments: {} },
    { output: [{ type: 'text', text: '{}' }] },
  )
  assert.ok(warned?.output.some((b) => b.text.includes(ROUTER_ROUND_BUDGET_MARKER)))
  genHook.afterRun!()

  assert.ok(guardEvents.some((e) => e.kind === 'guard.router_first_lookup_blocked'))
  assert.ok(guardEvents.some((e) => e.kind === 'guard.router_first_lookup_bypassed'))
  assert.ok(guardEvents.some((e) => e.kind === 'guard.router_round_budget_warned'))
})
