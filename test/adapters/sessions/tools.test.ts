// The no-wait guard (§6.1): the main session never blocks on time or results.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  planExtension,
  planPromptSections,
} from '../../../src/adapters/sessions/plan/plan-tools.ts'
import {
  roleExtension,
  rolePromptSections,
} from '../../../src/adapters/sessions/role/role-tools.ts'
import {
  isForbiddenSearchBashCommand,
  isSuperAgentStateBashCommand,
  isWaitingCommand,
  orchestratorExtension,
  orchestratorPromptSections,
  TOOL_PREFERENCES_PROMPT,
} from '../../../src/adapters/sessions/main/tools.ts'
import {
  CONTROL_PROMPT_TEXT,
  CONTROL_TOOL_NAMES,
  createControlTools,
} from '../../../src/adapters/sessions/main/control-tools.ts'
import type { SessionEngine } from '../../../src/hub/session/types.ts'
import type { PlanEngine } from '../../../src/hub/orchestration/plans/plan-sessions.ts'
import type { RoleEngine } from '../../../src/hub/orchestration/roles.ts'
import type { RoleConfig } from '../../../src/config/defaults.ts'
import { MIN_REQUIRED_QUESTION_CONTEXT_CHARS } from '../../../src/protocol/questions.ts'

test('waiting shell commands are caught', () => {
  for (const cmd of [
    'sleep 60',
    'sleep 5 && echo done',
    'wait $PID',
    'tail -f /var/log/app.log',
    'while true; do curl -s h; done',
    'until curl -s h; do :; done',
    'watch kubectl get pods',
    'inotifywait -e modify f',
    'bash -c "sleep 2"',
  ]) {
    assert.ok(isWaitingCommand(cmd), cmd)
  }
})

test('ordinary commands are allowed', () => {
  for (const cmd of [
    'ls -la',
    'git status',
    'npm test',
    'curl -s https://x/y',
    'cat file | grep sleepers',
  ]) {
    assert.equal(isWaitingCommand(cmd), false, cmd)
  }
})

test('forbidden search bash commands are caught', () => {
  for (const cmd of [
    'grep -rIl plan_sess ~/.superagent',
    'grep -n foo src/',
    'egrep "bar" a.txt',
    'fgrep baz a.txt',
    'find ~/.superagent -name "*.sqlite"',
    'sudo grep -R foo .',
    'bash -c "grep -rIl plan_sess ~/.superagent"',
    'ls -la && grep -n foo src/',
  ]) {
    assert.ok(isForbiddenSearchBashCommand(cmd), cmd)
  }
})

test('rg/fd/git-grep and ordinary bash stay allowed under search preferences', () => {
  for (const cmd of [
    'rg -n foo src/',
    'fd "session.sqlite" ~/.superagent',
    'git grep -n foo',
    'ls -la',
    'cat file | rg sleepers',
    'echo grep find',
  ]) {
    assert.equal(isForbiddenSearchBashCommand(cmd), false, cmd)
  }
})

test('tool preferences prompt is mandatory hard-constraint text', () => {
  assert.match(TOOL_PREFERENCES_PROMPT, /Tool Preferences \(Mandatory\)/)
  assert.match(TOOL_PREFERENCES_PROMPT, /Do not directly call `grep`\/`find`/)
  assert.match(TOOL_PREFERENCES_PROMPT, /use `rg` to search content and `fd`/)
})

test('embedded session prompts all include tool preferences', () => {
  const orch = orchestratorPromptSections().stable.find((s) => s.id === 'platform')?.text ?? ''
  assert.match(orch, /Tool Preferences \(Mandatory\)/)

  const plan =
    planPromptSections({ planId: 3, isReadOnly: true }).stable.find((s) => s.id === 'platform')
      ?.text ?? ''
  assert.match(plan, /Tool Preferences \(Mandatory\)/)

  const role: RoleConfig = {
    name: 'Coder',
    prompt: 'code',
    collaboration: 'solo',
    model: { provider: { name: 'x', kind: 'openai' }, modelId: 'm' },
    workers: ['local'],
  }
  const rolePlatform = rolePromptSections(role).stable.find((s) => s.id === 'platform')?.text ?? ''
  assert.match(rolePlatform, /Tool Preferences \(Mandatory\)/)
})

test('orchestrator prompt documents lifecycle hooks, sa_hooks, and PlanSession hook tools', () => {
  const orch = orchestratorPromptSections().stable.find((s) => s.id === 'platform')?.text ?? ''
  assert.match(orch, /propose_plan_hook/)
  assert.match(orch, /register_plan_target/)
  assert.match(orch, /set_plan_hook_context/)
  assert.match(orch, /hooks\.yaml/)
  assert.match(orch, /sa_hooks/)
  assert.match(orch, /section: "hooks"/)
  assert.match(orch, /save_memory.*NEVER acts as a lifecycle hook/i)
  assert.match(orch, /does NOT wake `PlanSession`/i)
  assert.match(orch, /superagent daemon restart/)

  assert.ok(CONTROL_TOOL_NAMES.has('sa_hooks'))
  assert.match(CONTROL_PROMPT_TEXT, /sa_hooks/)
  const tools = createControlTools({} as SessionEngine)
  const hooksTool = tools.find((t) => t.name === 'sa_hooks')
  assert.ok(hooksTool, 'createControlTools must include sa_hooks')
  assert.match(hooksTool.description, /\/bin\/sh -c/)
  assert.match(hooksTool.description, /SA_HOOK_CONTEXT_FILE/)
  const uiTool = tools.find((t) => t.name === 'sa_ui')
  assert.ok(uiTool)
  assert.match(uiTool.description, /hooks/)

  const planBase =
    planPromptSections({ planId: 3, isReadOnly: true }).stable.find((s) => s.id === 'base')?.text ??
    ''
  for (const promptText of [orch, planBase]) {
    assert.match(promptText, /\/bin\/sh -c/)
    assert.match(promptText, /SA_HOOK_CONTEXT_FILE/)
    assert.match(promptText, /SA_VAR_<KEY>/)
    assert.match(promptText, /tickets/)
    assert.match(promptText, /plan: \{/)
    assert.match(promptText, /mapfile/)
    assert.match(promptText, /multi-line inline scripts/i)
  }
})

test('superagent state bash guard blocks hooks.yaml', () => {
  assert.equal(isSuperAgentStateBashCommand('cat hooks.yaml'), true)
})

test('main and plan extensions register conversation_search and conversation_read with surface schemas', async () => {
  const calls: Array<{ surface: string; args: unknown }> = []
  const mainExt = orchestratorExtension({
    searchConversation: (args: unknown) => {
      calls.push({ surface: 'main:search', args })
      return { ok: true, hits: [] }
    },
    readConversation: (args: { id: number }) => {
      calls.push({ surface: 'main:read', args })
      return { ok: true, entry: { id: args.id } }
    },
  } as unknown as SessionEngine)

  const planExt = planExtension(() => undefined, 7, {
    isReadOnly: () => false,
    searchConversation: (planId: number, args: unknown) => {
      calls.push({ surface: `plan:${planId}:search`, args })
      return { ok: true, hits: [] }
    },
    readConversation: (planId: number, args: { id: number }) => {
      calls.push({ surface: `plan:${planId}:read`, args })
      return { ok: true, entry: { id: args.id } }
    },
  } as unknown as PlanEngine)

  const mainSearch = mainExt.tools?.find((t) => t.name === 'conversation_search')
  const mainRead = mainExt.tools?.find((t) => t.name === 'conversation_read')
  const planSearch = planExt.tools?.find((t) => t.name === 'conversation_search')
  const planRead = planExt.tools?.find((t) => t.name === 'conversation_read')
  assert.ok(mainSearch && mainRead && planSearch && planRead)

  const mainSearchProps =
    (mainSearch.parameters as { properties?: Record<string, unknown> }).properties ?? {}
  const planSearchProps =
    (planSearch.parameters as { properties?: Record<string, unknown> }).properties ?? {}
  assert.ok('triggerId' in mainSearchProps)
  assert.ok('scope' in mainSearchProps)
  assert.equal('triggerId' in planSearchProps, false)
  assert.equal('scope' in planSearchProps, false)

  await mainSearch.execute({ triggerId: 'TR-1', query: 'abc' } as never, {} as never, {} as never)
  await mainRead.execute({ triggerId: 'TR-1', id: 3 } as never, {} as never, {} as never)
  await planSearch.execute({ query: 'xyz' } as never, {} as never, {} as never)
  await planRead.execute({ id: 9 } as never, {} as never, {} as never)

  assert.deepEqual(calls, [
    { surface: 'main:search', args: { triggerId: 'TR-1', query: 'abc' } },
    { surface: 'main:read', args: { triggerId: 'TR-1', id: 3 } },
    { surface: 'plan:7:search', args: { query: 'xyz' } },
    { surface: 'plan:7:read', args: { id: 9 } },
  ])
})

test('roleExtension ask_user_question enforces shared context length and dangling-reference validation', async () => {
  const guardEvents: Array<{ kind: string; payload: unknown }> = []
  let engineCalled = 0
  const role: RoleConfig = {
    name: 'Coder',
    prompt: 'code',
    collaboration: 'solo',
    model: { provider: { name: 'x', kind: 'openai' }, modelId: 'm' },
    workers: ['local'],
  }
  const ext = roleExtension(role, 'T-42', {
    recordGuardEvent: (kind: string, payload: unknown) => {
      guardEvents.push({ kind, payload })
    },
    askUserQuestion: () => {
      engineCalled++
      return { ok: true }
    },
  } as unknown as RoleEngine)
  const tool = ext.tools?.find((t) => t.name === 'ask_user_question')
  assert.ok(tool)

  const firstText = (res: { output?: ReadonlyArray<{ type: string; text?: string }> }) => {
    const first = res.output?.[0]
    assert.ok(first && first.type === 'text' && typeof first.text === 'string')
    return first.text
  }

  // Short context rejected
  const shortOut = await tool.execute(
    {
      whyBlocked: 'need decision',
      context: 'too short',
      questions: [{ prompt: '按上面的方案继续吗？' }],
    } as never,
    {} as never,
    {} as never,
  )
  const shortParsed = JSON.parse(firstText(shortOut)) as {
    ok: boolean
    error: string
  }
  assert.equal(shortParsed.ok, false)
  assert.match(shortParsed.error, /context must contain at least/)
  assert.equal(guardEvents.length, 0)

  // First dangling backref blocked + records guard event
  const minContext = 'a'.repeat(MIN_REQUIRED_QUESTION_CONTEXT_CHARS)
  const danglingOut = await tool.execute(
    {
      whyBlocked: 'need decision',
      context: minContext,
      questions: [{ prompt: '按上面的方案继续吗？' }],
    } as never,
    {} as never,
    {} as never,
  )
  const danglingParsed = JSON.parse(firstText(danglingOut)) as {
    ok: boolean
    error: string
  }
  assert.equal(danglingParsed.ok, false)
  assert.match(danglingParsed.error, /上面的方案/)
  assert.deepEqual(guardEvents, [
    {
      kind: 'guard.question_missing_context',
      payload: { ticketId: 'T-42', reason: 'dangling_reference' },
    },
  ])
  assert.equal(engineCalled, 0)

  // Second attempt in same turn bypasses dangling check and calls engine
  const retryOut = await tool.execute(
    {
      whyBlocked: 'need decision',
      context: minContext,
      questions: [{ prompt: '按上面的方案继续吗？' }],
    } as never,
    {} as never,
    {} as never,
  )
  assert.equal(firstText(retryOut), JSON.stringify({ ok: true }))
  assert.equal(engineCalled, 1)
})
