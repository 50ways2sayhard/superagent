import { test } from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { ScriptedAgent, tempDbPath } from '../support/fakes.ts'
import { clientHub, type ClientHub } from '../support/client-hub.ts'
import { Runner } from '../../src/adapters/runner/runner.ts'
import { DEFAULT_SETTINGS, type RoleConfig } from '../../src/config/defaults.ts'
import type { ProfileInfo } from '../../src/protocol/assignment.ts'

async function follow(h: ClientHub, ref: string, token?: string) {
  let cursor = 0
  for (let i = 0; i < 100; i++) {
    const r = await h.call('/api/v1/updates', { ref, after: cursor, waitMs: 2000 }, token)
    assert.equal(r.status, 200)
    cursor = r.body.cursor
    if (r.body.settled) return r.body
  }
  throw new Error('never settled')
}

const claudeProfile: ProfileInfo = {
  id: 'claude-dev',
  agent: 'claude_code',
  provider: { name: 'anthropic', kind: 'approved_saas' },
  satisfies: ['coder.high'],
  capabilities: ['tools:write'],
  permissionMode: 'acceptEdits',
  effort: 'medium',
}

const codexProfile: ProfileInfo = {
  id: 'codex-dev',
  agent: 'codex',
  provider: { name: 'openai', kind: 'approved_saas' },
  satisfies: ['coder.high'],
  capabilities: ['tools:write'],
  sandboxPolicy: 'workspace-write',
  effort: 'medium',
}

const devRole: RoleConfig = {
  name: 'dev',
  prompt: 'Implement changes',
  model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-4-6' },
  workers: ['claude-dev'],
  collaboration: 'solo',
}

const codexRole: RoleConfig = {
  name: 'codex-dev',
  prompt: 'Implement changes',
  model: { provider: { name: 'openai', kind: 'approved_saas' }, modelId: 'gpt-5' },
  workers: ['codex-dev'],
  collaboration: 'solo',
}

const reviewRole: RoleConfig = {
  name: 'reviewer',
  prompt: 'Review changes',
  model: { provider: { name: 'anthropic', kind: 'approved_saas' }, modelId: 'claude-sonnet-4-6' },
  workers: ['claude-dev'],
  collaboration: 'solo',
}

test('ask, instruct, and reply validate permissionMode, sandboxPolicy, and effort and enforce ceilings with 403', async (t) => {
  const agent = new ScriptedAgent(() => [{ type: 'report', status: 'ready', summary: 'Done' }])
  const runner = new Runner({
    workRoot: `${tempDbPath()}.work`,
    agents: { 'claude-dev': agent, 'codex-dev': agent },
    profiles: [claudeProfile, codexProfile],
  })
  const h = await clientHub(t, {
    agent,
    overrides: {
      executor: runner,
      roles: [devRole, codexRole, reviewRole],
      settings: { ...DEFAULT_SETTINGS, defaultRole: 'dev' },
    },
  })

  // Invalid values -> 400
  const badMode = await h.call('/api/v1/ask', {
    text: 'hello',
    requestId: 'bad-1',
    permissionMode: 'superAdmin',
  })
  assert.equal(badMode.status, 400)

  const badSandbox = await h.call('/api/v1/instruct', {
    text: 'hello',
    requestId: 'bad-2',
    sandboxPolicy: 'unrestricted',
  })
  assert.equal(badSandbox.status, 400)

  const badEffort = await h.call('/api/v1/instruct', {
    text: 'hello',
    requestId: 'bad-3',
    effort: 'ultra',
  })
  assert.equal(badEffort.status, 400)

  // Claude profile only allows low/medium/high/max effort
  const badClaudeEffort = await h.call('/api/v1/instruct', {
    text: 'hello',
    requestId: 'bad-4',
    role: 'dev',
    effort: 'minimal',
  })
  assert.equal(badClaudeEffort.status, 400)

  // Escalation above Claude profile ceiling (acceptEdits) -> 403
  const escalateClaude = await h.call('/api/v1/instruct', {
    text: 'hello',
    requestId: 'esc-1',
    role: 'dev',
    permissionMode: 'bypassPermissions',
  })
  assert.equal(escalateClaude.status, 403)

  const escalateAuto = await h.call('/api/v1/ask', {
    text: 'hello',
    requestId: 'esc-2',
    role: 'dev',
    permissionMode: 'auto',
  })
  assert.equal(escalateAuto.status, 403)

  // Escalation above Codex profile ceiling (workspace-write) -> 403
  const escalateCodex = await h.call('/api/v1/instruct', {
    text: 'hello',
    requestId: 'esc-3',
    role: 'codex-dev',
    sandboxPolicy: 'danger-full-access',
  })
  assert.equal(escalateCodex.status, 403)

  // Write-capable override on plan mode or review role -> 403
  const planWrite = await h.call('/api/v1/instruct', {
    text: 'plan this change',
    mode: 'plan',
    requestId: 'ro-1',
    role: 'dev',
    permissionMode: 'acceptEdits',
  })
  assert.equal(planWrite.status, 403)

  const reviewWrite = await h.call('/api/v1/instruct', {
    text: 'review this PR',
    requestId: 'ro-2',
    role: 'reviewer',
    permissionMode: 'acceptEdits',
  })
  assert.equal(reviewWrite.status, 403)
})

test('session overrides persist on TicketPlacement, propagate to runner/journal, and update or clear on reply', async (t) => {
  let turn = 0
  const agent = new ScriptedAgent(() => {
    turn++
    return turn < 3
      ? [{ type: 'report', status: 'waiting', summary: `Turn ${turn} waiting` }]
      : [{ type: 'report', status: 'ready', summary: 'All done' }]
  })

  const runner = new Runner({
    workRoot: `${tempDbPath()}.work`,
    agents: { 'claude-dev': agent },
    profiles: [claudeProfile],
  })
  const h = await clientHub(t, {
    agent,
    overrides: {
      executor: runner,
      roles: [devRole],
      settings: { ...DEFAULT_SETTINGS, defaultRole: 'dev' },
    },
  })

  // Turn 1: instruct with plan + high effort
  const asked = await h.call('/api/v1/instruct', {
    text: 'Inspect the codebase first',
    requestId: 'sess-1',
    role: 'dev',
    permissionMode: 'plan',
    effort: 'high',
  })
  assert.equal(asked.status, 200)
  const first = await follow(h, asked.body.triggerId)
  assert.equal(first.phase, 'person/answer')
  const ticketId = first.ticketId as string

  assert.equal(agent.starts[0].permissionMode, 'plan')
  assert.equal(agent.starts[0].effort, 'high')
  assert.equal(agent.starts[0].readOnly, true)

  // TicketView exposes active overrides
  const tickets1 = await h.call('/api/v1/tickets', {})
  const view1 = tickets1.body.tickets.find((x: { id: string }) => x.id === ticketId)
  assert.equal(view1.permissionMode, 'plan')
  assert.equal(view1.effort, 'high')

  // Journal records applied overrides on assignment.launched
  const db = new DatabaseSync(h.dbPath, { readOnly: true })
  t.after(() => db.close())
  const launched1 = db
    .prepare(
      `SELECT data FROM journal WHERE ticket_id = ? AND kind = 'assignment.launched' ORDER BY seq ASC`,
    )
    .all(ticketId) as { data: string }[]
  assert.equal(launched1.length, 1)
  const launchedData1 = JSON.parse(launched1[0].data)
  assert.equal(launchedData1.permissionMode, 'plan')
  assert.equal(launchedData1.effort, 'high')

  // Reply attempting escalation above ceiling -> 403
  const badReply = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Use full access',
    requestId: 'sess-bad-reply',
    permissionMode: 'bypassPermissions',
  })
  assert.equal(badReply.status, 403)

  // Turn 2: reply switches to acceptEdits + low effort
  const reply2 = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Now apply the fix',
    requestId: 'sess-2',
    permissionMode: 'acceptEdits',
    effort: 'low',
  })
  assert.equal(reply2.status, 200)
  const second = await follow(h, ticketId)
  assert.equal(second.phase, 'person/answer')

  assert.equal(agent.starts[1].permissionMode, 'acceptEdits')
  assert.equal(agent.starts[1].effort, 'low')
  assert.equal(agent.starts[1].readOnly, undefined)

  const tickets2 = await h.call('/api/v1/tickets', {})
  const view2 = tickets2.body.tickets.find((x: { id: string }) => x.id === ticketId)
  assert.equal(view2.permissionMode, 'acceptEdits')
  assert.equal(view2.effort, 'low')

  // Turn 3: reply clears overrides back to profile default
  const reply3 = await h.call('/api/v1/reply', {
    ticketId,
    text: 'Finish up with defaults',
    requestId: 'sess-3',
    permissionMode: null,
    effort: null,
  })
  assert.equal(reply3.status, 200)
  const third = await follow(h, ticketId)
  assert.equal(third.phase, 'ended')

  assert.equal(agent.starts[2].permissionMode, undefined)
  assert.equal(agent.starts[2].effort, undefined)

  const tickets3 = await h.call('/api/v1/tickets', {})
  const view3 = tickets3.body.tickets.find((x: { id: string }) => x.id === ticketId)
  assert.equal(view3.permissionMode, undefined)
  assert.equal(view3.effort, undefined)
})
