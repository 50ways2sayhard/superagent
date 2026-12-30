// Unit tests for domain-grouped shared session tool factories under src/adapters/sessions/shared/.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { LiveDoc, type EntryRecord, type ToolRegistration } from '@earendil-works/pi-durable'
import { createConversationTools } from '../../../src/adapters/sessions/shared/conversation-tools.ts'
import { createMemoryTools } from '../../../src/adapters/sessions/shared/memory-tools.ts'
import { createWatchWakeupTools } from '../../../src/adapters/sessions/shared/watch-wakeup-tools.ts'
import { createNotifySessionTool } from '../../../src/adapters/sessions/shared/notify-tool.ts'
import { createRequestMcpAccessTool } from '../../../src/adapters/sessions/shared/mcp-codemode.ts'
import {
  createProseQuestionOnYield,
  formatMissingContextRejection,
  PROSE_QUESTION_GUARD_MARKER,
} from '../../../src/adapters/sessions/shared/prose-question-guard.ts'
import { validateAskUserQuestion } from '../../../src/adapters/sessions/shared/question-tool.ts'
import { jsonOut } from '../../../src/adapters/sessions/shared/tool-output.ts'
import {
  MIN_REQUIRED_QUESTION_CONTEXT_CHARS,
  SUFFICIENT_CONTEXT_FOR_BACKREF_CHARS,
} from '../../../src/protocol/questions.ts'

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

test('jsonOut: formats compact JSON by default and pretty JSON when requested', () => {
  assert.deepEqual(jsonOut({ ok: true, id: 7 }), {
    output: [{ type: 'text', text: '{"ok":true,"id":7}' }],
  })
  assert.deepEqual(jsonOut({ ok: true, id: 7 }, true), {
    output: [{ type: 'text', text: JSON.stringify({ ok: true, id: 7 }, null, 2) }],
  })
})

test('createConversationTools: router triggerId/scope fields, plan scoped fields, and unavailable fallbacks', async () => {
  const calls: Array<{ fn: string; args: unknown }> = []

  const routerTools = createConversationTools({
    includeTriggerId: true,
    includeScope: true,
    searchConversation: (args) => {
      calls.push({ fn: 'routerSearch', args })
      return { ok: true, hits: [{ id: 12 }] }
    },
    readConversation: (args) => {
      calls.push({ fn: 'routerRead', args })
      return { ok: true, entry: { id: 12, text: 'hello' } }
    },
  })

  assert.deepEqual(
    routerTools.map((t) => t.name),
    ['conversation_search', 'conversation_read'],
  )
  for (const tool of routerTools) {
    assert.equal(tool.replay, 'safe', `${tool.name} should have replay: safe`)
  }

  const routerSearch = getTool(routerTools, 'conversation_search')
  const routerSearchSchema = routerSearch.parameters as {
    properties?: Record<string, unknown>
    required?: string[]
  }
  assert.ok('triggerId' in (routerSearchSchema.properties ?? {}))
  assert.ok('scope' in (routerSearchSchema.properties ?? {}))
  assert.ok(routerSearchSchema.required?.includes('triggerId'))

  const routerRead = getTool(routerTools, 'conversation_read')
  const routerReadSchema = routerRead.parameters as {
    properties?: Record<string, unknown>
    required?: string[]
  }
  assert.ok('triggerId' in (routerReadSchema.properties ?? {}))
  assert.ok(routerReadSchema.required?.includes('triggerId'))

  const searchOut = await runTool(routerSearch, {
    triggerId: 'TR-1',
    query: 'migration',
    scope: 'main',
    relaxed: true,
  })
  assert.equal(searchOut, JSON.stringify({ ok: true, hits: [{ id: 12 }] }, null, 2))
  const readOut = await runTool(routerRead, { triggerId: 'TR-1', id: 12, around: 2 })
  assert.equal(readOut, JSON.stringify({ ok: true, entry: { id: 12, text: 'hello' } }, null, 2))

  const planTools = createConversationTools({
    searchConversation: (args) => {
      calls.push({ fn: 'planSearch', args })
      return { ok: true, hits: [] }
    },
    readConversation: (args) => {
      calls.push({ fn: 'planRead', args })
      return { ok: true, entry: { id: 5, text: 'plan msg' } }
    },
    descriptions: {
      search: 'plan search desc',
      read: 'plan read desc',
    },
  })

  const planSearch = getTool(planTools, 'conversation_search')
  const planRead = getTool(planTools, 'conversation_read')
  assert.equal(planSearch.description, 'plan search desc')
  assert.equal(planRead.description, 'plan read desc')
  const planSearchProps =
    (planSearch.parameters as { properties?: Record<string, unknown> }).properties ?? {}
  const planReadProps =
    (planRead.parameters as { properties?: Record<string, unknown> }).properties ?? {}
  assert.equal('triggerId' in planSearchProps, false)
  assert.equal('scope' in planSearchProps, false)
  assert.equal('triggerId' in planReadProps, false)

  await runTool(planSearch, { query: 'step 1', limit: 5 })
  await runTool(planRead, { id: 5, maxChars: 1000 })
  assert.deepEqual(calls[2], { fn: 'planSearch', args: { query: 'step 1', limit: 5 } })
  assert.deepEqual(calls[3], { fn: 'planRead', args: { id: 5, maxChars: 1000 } })

  const unavailableTools = createConversationTools({})
  assert.equal(
    await runTool(getTool(unavailableTools, 'conversation_search'), { query: 'x' }),
    JSON.stringify({ ok: false, error: 'conversation_search unavailable' }, null, 2),
  )
  assert.equal(
    await runTool(getTool(unavailableTools, 'conversation_read'), { id: 1 }),
    JSON.stringify({ ok: false, error: 'conversation_read unavailable' }, null, 2),
  )
})

test('validateAskUserQuestion: enforces required context length, dangling backrefs, and callback ordering', () => {
  const order: string[] = []

  // Short context rejected before dangling check when requireContext is true
  const shortRes = validateAskUserQuestion(
    {
      context: '   short   ',
      questions: [{ prompt: '按上面的方案继续吗？' }],
    },
    {
      requireContext: true,
      onDanglingBlocked: () => order.push('blocked'),
      onMissingContextEvent: () => order.push('event'),
    },
  )
  assert.ok(shortRes)
  assert.equal(
    shortRes.output[0]?.text,
    JSON.stringify({
      ok: false,
      error: `context must contain at least ${MIN_REQUIRED_QUESTION_CONTEXT_CHARS} non-whitespace characters explaining the background/proposal so the person can answer directly.`,
    }),
  )
  assert.deepEqual(order, [])

  // Optional context passes when no dangling reference
  assert.equal(
    validateAskUserQuestion({
      questions: [{ prompt: 'Which branch should we target?' }],
    }),
    undefined,
  )

  // Dangling back-reference triggers onDanglingBlocked before onMissingContextEvent
  const danglingOrder: string[] = []
  const danglingRes = validateAskUserQuestion(
    {
      context: 'a'.repeat(MIN_REQUIRED_QUESTION_CONTEXT_CHARS),
      questions: [{ prompt: '按上面的方案继续吗？' }],
    },
    {
      requireContext: true,
      onDanglingBlocked: () => danglingOrder.push('blocked'),
      onMissingContextEvent: (kind, reason) => danglingOrder.push(`${kind}:${reason}`),
    },
  )
  assert.ok(danglingRes)
  assert.equal(
    danglingRes.output[0]?.text,
    JSON.stringify({
      ok: false,
      error: formatMissingContextRejection('上面的方案'),
    }),
  )
  assert.deepEqual(danglingOrder, ['blocked', 'guard.question_missing_context:dangling_reference'])

  // skipDanglingCheck bypasses dangling rejection
  assert.equal(
    validateAskUserQuestion(
      {
        context: 'a'.repeat(MIN_REQUIRED_QUESTION_CONTEXT_CHARS),
        questions: [{ prompt: '按上面的方案继续吗？' }],
      },
      { requireContext: true, skipDanglingCheck: true },
    ),
    undefined,
  )

  // Sufficient context satisfies back-reference guard
  assert.equal(
    validateAskUserQuestion(
      {
        context: 'x'.repeat(SUFFICIENT_CONTEXT_FOR_BACKREF_CHARS),
        questions: [{ prompt: 'Proceed with the plan above?' }],
      },
      { requireContext: true },
    ),
    undefined,
  )
})

test('createProseQuestionOnYield: handles skip, scan, terminal tools, first nudge, and second bypass', async () => {
  const proseAnswer = {
    role: 'assistant',
    content: [{ type: 'text', text: 'Which option do you prefer?\nA. Fast\nB. Safe' }],
  }
  const normalAnswer = {
    role: 'assistant',
    content: [{ type: 'text', text: 'Done implementing the refactor.' }],
  }

  function makeApi(items: Array<Partial<EntryRecord>>, first = 10) {
    let snapshotCalls = 0
    const entryQueries: Array<{ query: unknown; limit: number }> = []
    return {
      get snapshotCalls() {
        return snapshotCalls
      },
      entryQueries,
      api: {
        conversationId: 'conv-1',
        snapshot: async (doc: unknown) => {
          snapshotCalls++
          assert.equal(doc, LiveDoc)
          return { run: { first } }
        },
        entries: async (query: unknown, limit: number) => {
          entryQueries.push({ query, limit })
          return { items }
        },
      },
    }
  }

  // shouldSkip short-circuits without scanning or calling onAllow
  {
    let allowed = 0
    const { api, snapshotCalls } = makeApi([])
    const onYield = createProseQuestionOnYield({
      terminalToolNames: new Set(['ask_user_question']),
      shouldSkip: () => true,
      nudgeMessage: 'nudge',
      onAllow: () => {
        allowed++
      },
    })
    assert.equal(await onYield(proseAnswer as never, api as never, {} as never), undefined)
    assert.equal(snapshotCalls, 0)
    assert.equal(allowed, 0)
  }

  // Non-question text calls onAllow and skips scan
  {
    let allowed = 0
    const mock = makeApi([])
    const onYield = createProseQuestionOnYield({
      terminalToolNames: new Set(['ask_user_question']),
      nudgeMessage: 'nudge',
      onAllow: () => {
        allowed++
      },
    })
    assert.equal(await onYield(normalAnswer as never, mock.api as never, {} as never), undefined)
    assert.equal(mock.snapshotCalls, 0)
    assert.equal(allowed, 1)
  }

  // shouldSkipBeforeScan calls onAllow and skips scan
  {
    let allowed = 0
    const mock = makeApi([])
    const onYield = createProseQuestionOnYield({
      terminalToolNames: new Set(['ask_user_question']),
      shouldSkipBeforeScan: () => true,
      nudgeMessage: 'nudge',
      onAllow: () => {
        allowed++
      },
    })
    assert.equal(await onYield(proseAnswer as never, mock.api as never, {} as never), undefined)
    assert.equal(mock.snapshotCalls, 0)
    assert.equal(allowed, 1)
  }

  // Terminal tool already called allows yield without event
  {
    let allowed = 0
    const events: string[] = []
    const mock = makeApi([
      {
        kind: 'pi.tool_result',
        model: [
          {
            role: 'toolResult',
            toolCallId: 'tc-1',
            toolName: 'ask_user_question',
            content: [],
            isError: false,
            timestamp: 1,
          },
        ],
      },
    ])
    const onYield = createProseQuestionOnYield({
      terminalToolNames: new Set(['ask_user_question']),
      nudgeMessage: 'nudge',
      onAllow: () => {
        allowed++
      },
      onEvent: (kind) => events.push(kind),
    })
    assert.equal(await onYield(proseAnswer as never, mock.api as never, {} as never), undefined)
    assert.equal(allowed, 1)
    assert.deepEqual(events, [])
    assert.deepEqual(mock.entryQueries, [
      { query: { minEntryId: 10, order: 'descending' }, limit: 50 },
    ])
  }

  // First prose hit nudges with resolved context; second hit calls onAllow before bypass event
  {
    const log: string[] = []
    const candidateEntries: Array<Partial<EntryRecord>> = [
      { kind: 'sa.candidate', data: { triggerId: 'TR-99' } },
    ]
    const mock1 = makeApi(candidateEntries)
    const onYield = createProseQuestionOnYield<string>({
      terminalToolNames: new Set(['ask_user_question']),
      resolve: ({ entries }) => {
        const cand = entries.find((e) => e.kind === 'sa.candidate')
        const tid = (cand?.data as { triggerId?: string } | undefined)?.triggerId
        return tid ? { message: 'use structured tool', context: tid } : undefined
      },
      onAllow: () => log.push('allow'),
      onEvent: (kind, info) => log.push(`${kind}:${info.reason}:${info.context}`),
    })

    const res1 = await onYield(proseAnswer as never, mock1.api as never, {} as never)
    assert.deepEqual(res1, {
      kind: 'continue',
      continue: `${PROSE_QUESTION_GUARD_MARKER}\nuse structured tool`,
    })
    assert.deepEqual(log, ['guard.prose_question_nudged:option_list:TR-99'])

    log.length = 0
    const mock2 = makeApi([
      {
        kind: 'pi.user',
        model: [
          {
            role: 'user',
            content: `${PROSE_QUESTION_GUARD_MARKER}\nuse structured tool`,
            timestamp: 2,
          },
        ],
      },
      ...candidateEntries,
    ])
    const res2 = await onYield(proseAnswer as never, mock2.api as never, {} as never)
    assert.equal(res2, undefined)
    assert.deepEqual(log, ['allow', 'guard.prose_question_bypassed:option_list:TR-99'])
  }
})
