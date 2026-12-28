// Unit tests for domain-grouped shared session tool factories under src/adapters/sessions/shared/.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { ToolRegistration } from '@earendil-works/pi-durable'
import { createMemoryTools } from '../../../src/adapters/sessions/shared/memory-tools.ts'
import { createWatchWakeupTools } from '../../../src/adapters/sessions/shared/watch-wakeup-tools.ts'
import { createNotifySessionTool } from '../../../src/adapters/sessions/shared/notify-tool.ts'
import { createRequestMcpAccessTool } from '../../../src/adapters/sessions/shared/mcp-codemode.ts'

async function runTool(
  tool: ToolRegistration,
  args: Record<string, unknown> = {},
): Promise<string> {
  const res = await tool.execute(args as never, {} as never, {} as never)
  const first = res.output?.[0]
  assert.ok(first && first.type === 'text', `expected text output from ${tool.name}`)
  return first.text
}

function getTool(tools: ToolRegistration[], name: string): ToolRegistration {
  const found = tools.find((t) => t.name === name)
  assert.ok(found, `expected tool ${name}`)
  return found
}

test('createMemoryTools: happy paths, replay flags, JSON formatting, and includeArchived toggling', async () => {
  const calls: Array<{ fn: string; args: unknown }> = []

  const planTools = createMemoryTools({
    includeArchived: true,
    saveMemory: (args) => {
      calls.push({ fn: 'saveMemory', args })
      return { ok: true, id: 1 }
    },
    readMemory: (args) => {
      calls.push({ fn: 'readMemory', args })
      return { ok: true, memory: { id: 1, key: 'repo.build', content: 'npm test' } }
    },
    listMemories: (args) => {
      calls.push({ fn: 'listMemories', args })
      return { items: [{ id: 1, key: 'repo.build' }] }
    },
    descriptions: {
      saveMemory: 'plan save description',
      listMemories: 'plan list description',
    },
  })

  assert.deepEqual(
    planTools.map((t) => t.name),
    ['save_memory', 'read_memory', 'list_memories'],
  )
  for (const tool of planTools) {
    assert.equal(tool.replay, 'safe', `${tool.name} should have replay: safe`)
  }

  const saveTool = getTool(planTools, 'save_memory')
  assert.equal(saveTool.description, 'plan save description')
  const saveOut = await runTool(saveTool, {
    scopeKind: 'plan',
    key: 'repo.build',
    abstract: 'Run npm test',
    content: 'Details',
  })
  assert.equal(saveOut, JSON.stringify({ ok: true, id: 1 }))

  const readTool = getTool(planTools, 'read_memory')
  const readOut = await runTool(readTool, { id: 1 })
  assert.equal(
    readOut,
    JSON.stringify(
      { ok: true, memory: { id: 1, key: 'repo.build', content: 'npm test' } },
      null,
      2,
    ),
  )

  const planListTool = getTool(planTools, 'list_memories')
  assert.equal(planListTool.description, 'plan list description')
  const planProps =
    (planListTool.parameters as { properties?: Record<string, unknown> }).properties ?? {}
  assert.ok(
    'includeArchived' in planProps,
    'plan list_memories schema should include includeArchived',
  )
  const listOut = await runTool(planListTool, { scopeKind: 'plan', includeArchived: true })
  assert.equal(listOut, JSON.stringify({ items: [{ id: 1, key: 'repo.build' }] }, null, 2))

  const roleTools = createMemoryTools({})
  const roleListTool = getTool(roleTools, 'list_memories')
  const roleProps =
    (roleListTool.parameters as { properties?: Record<string, unknown> }).properties ?? {}
  assert.equal(
    'includeArchived' in roleProps,
    false,
    'role list_memories schema should omit includeArchived',
  )

  assert.equal(calls.length, 3)
  assert.deepEqual(calls[2].args, { scopeKind: 'plan', includeArchived: true })
})

test('createMemoryTools: unavailable callback fallbacks preserve exact payloads and formatting', async () => {
  const tools = createMemoryTools({})
  const saveOut = await runTool(getTool(tools, 'save_memory'), {
    scopeKind: 'role',
    key: 'env.node',
    abstract: 'Node 24',
  })
  assert.equal(saveOut, JSON.stringify({ ok: false, error: 'save_memory unavailable' }))

  const readOut = await runTool(getTool(tools, 'read_memory'), { key: 'env.node' })
  assert.equal(readOut, JSON.stringify({ ok: false, error: 'read_memory unavailable' }, null, 2))

  const listOut = await runTool(getTool(tools, 'list_memories'), {})
  assert.equal(listOut, JSON.stringify({ error: 'list_memories unavailable' }, null, 2))
})

test('createWatchWakeupTools: happy paths, argumentsJson parsing, and malformed JSON rejection', async () => {
  const receivedWatchArgs: unknown[] = []
  const tools = createWatchWakeupTools({
    watchExternal: (args) => {
      receivedWatchArgs.push(args)
      return { ok: true, watchId: 'W-1', mode: args.mode }
    },
    unwatchExternal: (args) => ({ ok: true, cancelled: args.watchId === 'W-1' }),
    listWatches: () => ({ watches: [{ id: 'W-1' }], wakeups: [{ key: 'k1' }] }),
    scheduleWakeup: (args) => ({ ok: true, wakeupId: `WU-${args.key}`, wakeAt: 12345 }),
    cancelWakeup: (args) => ({ ok: true, cancelled: args.key === 'k1' }),
  })

  assert.deepEqual(
    tools.map((t) => t.name),
    ['watch_external', 'unwatch_external', 'list_watches', 'schedule_wakeup', 'cancel_wakeup'],
  )
  for (const tool of tools) {
    assert.equal(tool.replay, 'safe', `${tool.name} should have replay: safe`)
  }

  const watchTool = getTool(tools, 'watch_external')

  // Valid JSON object
  const okOut = await runTool(watchTool, {
    integrationId: 'github',
    mode: 'mcp_poll',
    label: 'CI status',
    tool: 'get_check_runs',
    argumentsJson: '{"owner":"acme","repo":"app"}',
    extractPath: 'status',
    condition: 'equals',
    expected: 'completed',
  })
  assert.equal(okOut, JSON.stringify({ ok: true, watchId: 'W-1', mode: 'mcp_poll' }))
  assert.deepEqual((receivedWatchArgs[0] as { arguments: unknown }).arguments, {
    owner: 'acme',
    repo: 'app',
  })

  // Non-object JSON falls back to {}
  await runTool(watchTool, {
    integrationId: 'github',
    mode: 'webhook',
    label: 'Array args',
    argumentsJson: '[1, 2, 3]',
  })
  assert.deepEqual((receivedWatchArgs[1] as { arguments: unknown }).arguments, {})

  // Malformed JSON rejected before callback invocation
  const errOut = await runTool(watchTool, {
    integrationId: 'github',
    mode: 'mcp_poll',
    label: 'Bad JSON',
    argumentsJson: '{not valid json',
  })
  const parsedErr = JSON.parse(errOut) as { ok: boolean; error: string }
  assert.equal(parsedErr.ok, false)
  assert.match(parsedErr.error, /^invalid argumentsJson: /)
  assert.equal(receivedWatchArgs.length, 2, 'malformed argumentsJson must not invoke watchExternal')

  const unwatchOut = await runTool(getTool(tools, 'unwatch_external'), { watchId: 'W-1' })
  assert.equal(unwatchOut, JSON.stringify({ ok: true, cancelled: true }))

  const listOut = await runTool(getTool(tools, 'list_watches'), {})
  assert.equal(
    listOut,
    JSON.stringify({ watches: [{ id: 'W-1' }], wakeups: [{ key: 'k1' }] }, null, 2),
  )

  const schedOut = await runTool(getTool(tools, 'schedule_wakeup'), {
    key: 'k1',
    about: 'check PR',
    afterSeconds: 60,
  })
  assert.equal(schedOut, JSON.stringify({ ok: true, wakeupId: 'WU-k1', wakeAt: 12345 }))

  const cancelOut = await runTool(getTool(tools, 'cancel_wakeup'), { key: 'k1' })
  assert.equal(cancelOut, JSON.stringify({ ok: true, cancelled: true }))
})

test('createWatchWakeupTools: unavailable fallbacks', async () => {
  const tools = createWatchWakeupTools({})

  assert.equal(
    await runTool(getTool(tools, 'watch_external'), {
      integrationId: 'gh',
      mode: 'webhook',
      label: 'test',
    }),
    JSON.stringify({ ok: false, error: 'watch_external unavailable' }),
  )
  assert.equal(
    await runTool(getTool(tools, 'unwatch_external'), { watchId: 'W-1' }),
    JSON.stringify({ ok: false, error: 'unwatch_external unavailable' }),
  )
  assert.equal(
    await runTool(getTool(tools, 'list_watches'), {}),
    JSON.stringify({ watches: [], wakeups: [] }, null, 2),
  )
  assert.equal(
    await runTool(getTool(tools, 'schedule_wakeup'), { key: 'k1', about: 'retry' }),
    JSON.stringify({ ok: false, error: 'schedule_wakeup unavailable' }),
  )
  assert.equal(
    await runTool(getTool(tools, 'cancel_wakeup'), { key: 'k1' }),
    JSON.stringify({ ok: false, error: 'cancel_wakeup unavailable' }),
  )
})

test('createNotifySessionTool: three-way target normalization and unavailable fallback', async () => {
  const received: unknown[] = []
  const tool = createNotifySessionTool({
    notifySession: (args) => {
      received.push(args)
      return { ok: true, noticeId: 'N-1', deduped: false }
    },
    description: 'custom notify description',
  })

  assert.equal(tool.name, 'notify_session')
  assert.equal(tool.replay, 'safe')
  assert.equal(tool.description, 'custom notify description')

  // plan target
  const planRes = await runTool(tool, {
    target: { kind: 'plan', planId: 42 },
    topic: 'progress',
    title: 'Done',
    body: 'Step completed',
    dedupeKey: 'k-plan',
  })
  assert.equal(planRes, JSON.stringify({ ok: true, noticeId: 'N-1', deduped: false }))
  assert.deepEqual(received[0], {
    target: { kind: 'plan', planId: 42 },
    topic: 'progress',
    title: 'Done',
    body: 'Step completed',
    dedupeKey: 'k-plan',
  })

  // ticket target (with value and with omitted ticketId)
  await runTool(tool, {
    target: { kind: 'ticket', ticketId: 'T-123' },
    topic: 'update',
    title: 'Heads up',
    body: 'Check branch',
  })
  assert.deepEqual(received[1], {
    target: { kind: 'ticket', ticketId: 'T-123' },
    topic: 'update',
    title: 'Heads up',
    body: 'Check branch',
    dedupeKey: undefined,
  })

  await runTool(tool, {
    target: { kind: 'ticket' },
    topic: 'update',
    title: 'Empty ticket',
    body: 'Missing ticketId',
  })
  assert.deepEqual((received[2] as { target: unknown }).target, { kind: 'ticket', ticketId: '' })

  // main target
  await runTool(tool, {
    target: { kind: 'main', planId: 99, ticketId: 'ignored' },
    topic: 'alert',
    title: 'Main alert',
    body: 'Needs triage',
  })
  assert.deepEqual((received[3] as { target: unknown }).target, { kind: 'main' })

  // unavailable fallback
  const unavailableTool = createNotifySessionTool({})
  const fallback = await runTool(unavailableTool, {
    target: { kind: 'main' },
    topic: 'alert',
    title: 'Main alert',
    body: 'Needs triage',
  })
  assert.equal(fallback, JSON.stringify({ ok: false, error: 'notify_session unavailable' }))
})

test('createRequestMcpAccessTool: happy path and unavailable fallback', async () => {
  const received: unknown[] = []
  const tool = createRequestMcpAccessTool({
    requestMcpAccess: (args) => {
      received.push(args)
      return { ok: true, proposalId: 'P-1', status: 'pending' }
    },
  })

  assert.equal(tool.name, 'request_mcp_access')
  assert.equal(tool.replay, 'safe')

  const okOut = await runTool(tool, {
    integrationId: 'github',
    reason: 'Need write access to create PR',
    enableServer: true,
    accessMode: 'read_write',
    grantToRole: 'Coder',
  })
  assert.equal(okOut, JSON.stringify({ ok: true, proposalId: 'P-1', status: 'pending' }))
  assert.deepEqual(received[0], {
    integrationId: 'github',
    reason: 'Need write access to create PR',
    enableServer: true,
    accessMode: 'read_write',
    grantToRole: 'Coder',
  })

  const unavailableTool = createRequestMcpAccessTool({})
  const fallback = await runTool(unavailableTool, {
    integrationId: 'github',
    reason: 'Need access',
  })
  assert.equal(fallback, JSON.stringify({ ok: false, error: 'request_mcp_access unavailable' }))
})
