// The no-wait guard (§6.1): the main session never blocks on time or results.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { planPromptSections } from '../../../src/adapters/sessions/plan/plan-tools.ts'
import { rolePromptSections } from '../../../src/adapters/sessions/role/role-tools.ts'
import {
  isForbiddenSearchBashCommand,
  isSuperAgentStateBashCommand,
  isWaitingCommand,
  orchestratorPromptSections,
  TOOL_PREFERENCES_PROMPT,
} from '../../../src/adapters/sessions/main/tools.ts'
import {
  CONTROL_PROMPT_TEXT,
  CONTROL_TOOL_NAMES,
  createControlTools,
} from '../../../src/adapters/sessions/main/control-tools.ts'
import type { SessionEngine } from '../../../src/hub/session/types.ts'
import type { RoleConfig } from '../../../src/config/defaults.ts'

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
