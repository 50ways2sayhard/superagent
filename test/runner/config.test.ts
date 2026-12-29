import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { parse } from 'yaml'
import {
  loadRunnerConfig,
  saveRunnerProfiles,
  toProfileInfo,
} from '../../src/adapters/runner/runtime.ts'
import { tempDbPath } from '../support/fakes.ts'

const workersYaml = (profile: string) => {
  const path = join(dirname(tempDbPath()), 'workers.yaml')
  writeFileSync(path, `workspace: { root: work }\nprofiles:\n  - ${profile}\n`)
  return path
}

test('every profile in workers.yaml names the Capability Classes Placement may give it', async () => {
  const base = 'id: claude, agent: claude_code, provider: { name: anthropic, kind: approved_saas }'

  await assert.rejects(
    () => loadRunnerConfig(workersYaml(`{ ${base} }`)),
    /profile claude: satisfies must list at least one Capability Class/,
  )
  assert.deepEqual(
    (await loadRunnerConfig(workersYaml(`{ ${base}, satisfies: [coder.high] }`))).config.profiles[0]
      .satisfies,
    ['coder.high'],
  )
})

test('saveRunnerProfiles persists profiles and preserves workspace and skills.local', async () => {
  const path = join(dirname(tempDbPath()), 'workers.yaml')
  writeFileSync(
    path,
    [
      'skills:',
      '  local:',
      '    - path: ~/my-skills',
      '      bind: match',
      '      when: { capability: researcher.browser }',
      'workspace:',
      '  root: custom-work',
      '  prepare: echo prep',
      'profiles:',
      '  - id: old',
      '    agent: claude_code',
      '    provider: { name: anthropic, kind: approved_saas }',
      '    satisfies: [coder.high]',
    ].join('\n'),
  )

  const profiles = [
    {
      id: 'claude-opus',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      model: 'opus',
      effort: 'high',
      satisfies: ['coder.high'],
      capabilities: ['tools:write', 'network:git'],
      bin: '/usr/local/bin/claude',
      args: ['--permission-mode', 'bypassPermissions'],
    },
    {
      id: 'private-coder',
      agent: 'pi',
      piProvider: 'corp-llm',
      provider: { name: 'corp-llm', kind: 'private' },
      model: 'corp-coder-70b',
      effort: 'minimal',
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]

  saveRunnerProfiles(path, profiles)
  const loaded = await loadRunnerConfig(path, { allowEmpty: true })
  assert.deepEqual(loaded.config.workspace, { root: 'custom-work', prepare: 'echo prep' })
  assert.deepEqual(loaded.config.skills, {
    local: [{ path: '~/my-skills', bind: 'match', when: { capability: 'researcher.browser' } }],
  })
  assert.deepEqual(loaded.config.profiles.map(toProfileInfo), profiles)

  // Invalid effort for claude_code (`off`) must be rejected on load.
  saveRunnerProfiles(path, [
    {
      ...profiles[0],
      effort: 'off',
    },
  ])
  await assert.rejects(() => loadRunnerConfig(path, { allowEmpty: true }), /effort must be one of/)

  saveRunnerProfiles(path, [])
  const rawAfterClear = parse(readFileSync(path, 'utf8')) as Record<string, unknown>
  assert.deepEqual(rawAfterClear.workspace, { root: 'custom-work', prepare: 'echo prep' })
  assert.deepEqual(rawAfterClear.profiles, [])
})

test('loadRunnerConfig and saveRunnerProfiles validate and persist permission_mode and sandbox_policy', async () => {
  const path = join(dirname(tempDbPath()), 'workers.yaml')
  const profiles = [
    {
      id: 'claude-safe',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      permissionMode: 'acceptEdits' as const,
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
    {
      id: 'codex-ws',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      sandboxPolicy: 'workspace-write' as const,
      satisfies: ['coder.high'],
      capabilities: ['tools:write'],
    },
  ]

  saveRunnerProfiles(path, profiles)
  const raw = parse(readFileSync(path, 'utf8')) as {
    profiles: Array<Record<string, unknown>>
  }
  assert.equal(raw.profiles[0].permission_mode, 'acceptEdits')
  assert.equal(raw.profiles[1].sandbox_policy, 'workspace-write')

  const loaded = await loadRunnerConfig(path)
  assert.deepEqual(loaded.config.profiles.map(toProfileInfo), profiles)

  // Invalid permission_mode value is rejected.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: c1, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], permission_mode: yolo }',
        ),
      ),
    /permission_mode must be one of/,
  )

  // permission_mode on non-claude_code agent is rejected.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: x1, agent: codex, provider: { name: openai, kind: approved_saas }, satisfies: [coder.high], permission_mode: acceptEdits }',
        ),
      ),
    /permission_mode is only supported for claude_code/,
  )

  // Invalid sandbox_policy value is rejected.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: x2, agent: codex, provider: { name: openai, kind: approved_saas }, satisfies: [coder.high], sandbox_policy: open }',
        ),
      ),
    /sandbox_policy must be one of/,
  )

  // sandbox_policy on non-codex agent is rejected.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: c2, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], sandbox_policy: workspace-write }',
        ),
      ),
    /sandbox_policy is only supported for codex/,
  )

  // Conflicting permission_mode and --permission-mode in args is rejected.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: c3, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], permission_mode: acceptEdits, args: ["--permission-mode", "bypassPermissions"] }',
        ),
      ),
    /conflicts with --permission-mode/,
  )

  // --dangerously-skip-permissions in args is rejected both with and without permission_mode.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: c4, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], permission_mode: acceptEdits, args: ["--dangerously-skip-permissions"] }',
        ),
      ),
    /conflicts with --dangerously-skip-permissions/,
  )
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: c5, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], args: ["--dangerously-skip-permissions"] }',
        ),
      ),
    /--dangerously-skip-permissions in args is not allowed/,
  )

  // Conflicting sandbox_policy and -s in args is rejected.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: x3, agent: codex, provider: { name: openai, kind: approved_saas }, satisfies: [coder.high], sandbox_policy: workspace-write, args: ["-s", "danger-full-access"] }',
        ),
      ),
    /conflicts with sandbox flag/,
  )

  // Legacy profile without permission_mode using --permission-mode in args still loads cleanly.
  const legacy = await loadRunnerConfig(
    workersYaml(
      '{ id: c-legacy, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], args: ["--permission-mode", "bypassPermissions"] }',
    ),
  )
  assert.equal(legacy.config.profiles[0].permissionMode, undefined)
  assert.deepEqual(legacy.config.profiles[0].args, ['--permission-mode', 'bypassPermissions'])
})
