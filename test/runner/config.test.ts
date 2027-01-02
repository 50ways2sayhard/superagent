import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, statSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { parse } from 'yaml'
import {
  loadRunnerConfig,
  saveRunnerProfiles,
  toProfileInfo,
} from '../../src/adapters/runner/runtime.ts'
import {
  agentSupportsMaxCostUsd,
  parseMaxCostUsd,
  parseProfileEnv,
  type ProfileInfo,
} from '../../src/protocol/assignment.ts'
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

test('loadRunnerConfig and saveRunnerProfiles validate and persist budget caps, env, and CLI flag conflicts', async () => {
  const path = join(dirname(tempDbPath()), 'workers.yaml')
  const profiles: ProfileInfo[] = [
    {
      id: 'claude-capped',
      agent: 'claude_code',
      provider: { name: 'anthropic', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      maxConcurrent: 2,
      maxCostUsd: 5.5,
      maxTurns: 40,
      env: {
        ANTHROPIC_BASE_URL: 'https://gateway.internal/v1',
        ANTHROPIC_API_KEY: 'sk-ant-secret-123',
      },
    },
    {
      id: 'codex-env',
      agent: 'codex',
      provider: { name: 'openai', kind: 'approved_saas' },
      satisfies: ['coder.high'],
      maxConcurrent: 1,
      maxTurns: 15,
      env: {
        OPENAI_API_KEY: 'sk-openai-secret',
      },
    },
  ]

  saveRunnerProfiles(path, profiles)
  if (process.platform !== 'win32') {
    assert.equal(statSync(path).mode & 0o777, 0o600)
  }
  const raw = parse(readFileSync(path, 'utf8')) as {
    profiles: Array<Record<string, unknown>>
  }
  assert.equal(raw.profiles[0].max_concurrent, 2)
  assert.equal(raw.profiles[0].max_cost_usd, 5.5)
  assert.equal(raw.profiles[0].max_turns, 40)
  assert.deepEqual(raw.profiles[0].env, profiles[0].env)

  const loaded = await loadRunnerConfig(path)
  assert.deepEqual(loaded.config.profiles.map(toProfileInfo), profiles)

  // Invalid numeric bounds rejected on load.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: b1, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], max_cost_usd: 0 }',
        ),
      ),
    /max_cost_usd must be a positive number/,
  )
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: b2, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], max_turns: 1.5 }',
        ),
      ),
    /max_turns must be a positive integer/,
  )
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: b3, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], max_concurrent: 0 }',
        ),
      ),
    /max_concurrent must be a positive integer/,
  )

  // Invalid env keys and non-string env values rejected on load.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: e1, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], env: { "123BAD": "x" } }',
        ),
      ),
    /invalid environment variable name/,
  )
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: e2, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], env: { GOOD_KEY: 123 } }',
        ),
      ),
    /env\.GOOD_KEY must be a string/,
  )

  // Conflicting CLI flags in args rejected on load.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: cf1, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], max_cost_usd: 5, args: ["--max-budget-usd", "10"] }',
        ),
      ),
    /max_cost_usd \(5\) conflicts with --max-budget-usd 10/,
  )
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: cf2, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], max_turns: 20, args: ["--max-turns=50"] }',
        ),
      ),
    /max_turns \(20\) conflicts with --max-turns 50/,
  )

  // saveRunnerProfiles also validates bounds, env keys, and CLI conflicts.
  assert.throws(
    () =>
      saveRunnerProfiles(path, [
        {
          ...profiles[0],
          maxCostUsd: -1,
        },
      ]),
    /max_cost_usd must be a positive number/,
  )
  assert.throws(
    () =>
      saveRunnerProfiles(path, [
        {
          ...profiles[0],
          env: { 'BAD-KEY': 'val' },
        },
      ]),
    /invalid environment variable name/,
  )
  assert.throws(
    () =>
      saveRunnerProfiles(path, [
        {
          ...profiles[0],
          maxTurns: 10,
          args: ['--max-turns', '99'],
        },
      ]),
    /max_turns \(10\) conflicts with --max-turns 99/,
  )

  // Legacy workers.yaml without budget caps or env loads cleanly with unlimited defaults.
  const legacy = await loadRunnerConfig(
    workersYaml(
      '{ id: legacy-unlimited, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high] }',
    ),
  )
  const info = toProfileInfo(legacy.config.profiles[0])
  assert.equal(info.maxConcurrent, undefined)
  assert.equal(info.maxCostUsd, undefined)
  assert.equal(info.maxTurns, undefined)
  assert.equal(info.env, undefined)

  // parseProfileEnv & loadRunnerConfig reject SA_*, INHERITED_SESSION_VARS, dangerous loader/runtime vars, and whitespace-padded keys.
  for (const blocked of [
    'SA_TOKEN',
    'sa_db',
    'SA_ADMIN',
    'CLAUDECODE',
    'SUPERAGENT_CONFIG',
    'GITHUB_WEBHOOK_SECRET',
    'LD_PRELOAD',
    'DYLD_INSERT_LIBRARIES',
    'NODE_OPTIONS',
  ]) {
    assert.throws(
      () => parseProfileEnv({ [blocked]: 'x' }, 'env'),
      /reserved prefix SA_|restricted/,
    )
    await assert.rejects(
      () =>
        loadRunnerConfig(
          workersYaml(
            `{ id: blk, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], env: { ${blocked}: "x" } }`,
          ),
        ),
      /reserved prefix SA_|restricted/,
    )
  }
  assert.throws(
    () => parseProfileEnv({ ' FOO ': 'bar' }, 'env'),
    /invalid environment variable name/,
  )

  // Multi-occurrence Claude budget flags catch conflicts on later occurrences.
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: cf3, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], max_cost_usd: 5, args: ["--max-budget-usd", "5", "--max-budget-usd", "999"] }',
        ),
      ),
    /max_cost_usd \(5\) conflicts with --max-budget-usd 999/,
  )
  await assert.rejects(
    () =>
      loadRunnerConfig(
        workersYaml(
          '{ id: cf4, agent: claude_code, provider: { name: anthropic, kind: approved_saas }, satisfies: [coder.high], max_turns: 10, args: ["--max-turns=10", "--max-turns=50"] }',
        ),
      ),
    /max_turns \(10\) conflicts with --max-turns 50/,
  )
})

test('agentSupportsMaxCostUsd and parseMaxCostUsd gate budget caps by agent capability', () => {
  assert.equal(agentSupportsMaxCostUsd('claude_code'), true)
  assert.equal(agentSupportsMaxCostUsd('pi'), true)
  assert.equal(agentSupportsMaxCostUsd('codex'), false)

  assert.equal(parseMaxCostUsd(5.5, 'maxCostUsd', 'claude_code'), 5.5)
  assert.equal(parseMaxCostUsd(2.25, 'maxCostUsd', 'pi'), 2.25)
  assert.equal(parseMaxCostUsd(undefined, 'maxCostUsd', 'codex'), undefined)
  assert.equal(parseMaxCostUsd(null, 'maxCostUsd', 'codex'), undefined)
  assert.throws(
    () => parseMaxCostUsd(5, 'maxCostUsd', 'codex'),
    /maxCostUsd is only supported for claude_code and pi profiles/,
  )
})

test('loadRunnerConfig tolerates legacy codex max_cost_usd on boot and logs a startup warning', async () => {
  const warnings: string[] = []
  const origWarn = console.warn
  console.warn = (...args: unknown[]) => {
    warnings.push(args.map((a) => String(a)).join(' '))
  }
  try {
    const loaded = await loadRunnerConfig(
      workersYaml(
        '{ id: codex-legacy, agent: codex, provider: { name: openai, kind: approved_saas }, satisfies: [coder.high], max_cost_usd: 5.0, max_turns: 40 }',
      ),
    )
    const info = toProfileInfo(loaded.config.profiles[0])
    assert.equal(info.agent, 'codex')
    assert.equal(info.maxCostUsd, 5.0)
    assert.equal(info.maxTurns, 40)
    assert.equal(warnings.length, 1)
    assert.match(warnings[0], /codex-legacy.*max_cost_usd.*not enforced.*codex/i)
  } finally {
    console.warn = origWarn
  }
})

test('saveRunnerProfiles rejects new or modified codex max_cost_usd while tolerating untouched legacy codex profiles on disk', () => {
  const path = join(dirname(tempDbPath()), 'workers-legacy-codex.yaml')
  const claudeProfile: ProfileInfo = {
    id: 'claude-main',
    agent: 'claude_code',
    provider: { name: 'anthropic', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    maxCostUsd: 5,
    maxTurns: 40,
  }
  const newCodexWithCap: ProfileInfo = {
    id: 'codex-new',
    agent: 'codex',
    provider: { name: 'openai', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    maxCostUsd: 5,
  }

  // Newly created codex profile with maxCostUsd is rejected.
  assert.throws(
    () => saveRunnerProfiles(path, [claudeProfile, newCodexWithCap]),
    /max_cost_usd is only supported for claude_code and pi profiles/,
  )

  // Seed a legacy workers.yaml containing an existing codex profile with max_cost_usd: 5.
  writeFileSync(
    path,
    [
      'workspace:',
      '  root: /tmp/work',
      'profiles:',
      '  - id: claude-main',
      '    agent: claude_code',
      '    provider: { name: anthropic, kind: approved_saas }',
      '    satisfies: [coder.high]',
      '    max_cost_usd: 5',
      '  - id: codex-legacy',
      '    agent: codex',
      '    provider: { name: openai, kind: approved_saas }',
      '    satisfies: [coder.high]',
      '    max_cost_usd: 5',
      '    max_turns: 40',
      '',
    ].join('\n'),
  )

  const legacyCodex: ProfileInfo = {
    id: 'codex-legacy',
    agent: 'codex',
    provider: { name: 'openai', kind: 'approved_saas' },
    satisfies: ['coder.high'],
    maxCostUsd: 5,
    maxTurns: 40,
  }

  // Saving an unrelated profile alongside the untouched legacy codex profile succeeds.
  saveRunnerProfiles(path, [{ ...claudeProfile, maxCostUsd: 8 }, legacyCodex])
  const afterUnrelated = parse(readFileSync(path, 'utf8')) as {
    profiles: Array<Record<string, unknown>>
  }
  assert.equal(afterUnrelated.profiles[0].max_cost_usd, 8)
  assert.equal(afterUnrelated.profiles[1].max_cost_usd, 5)

  // Modifying the legacy codex profile's maxCostUsd is rejected.
  assert.throws(
    () => saveRunnerProfiles(path, [claudeProfile, { ...legacyCodex, maxCostUsd: 10 }]),
    /max_cost_usd is only supported for claude_code and pi profiles/,
  )

  // Switching claude-main to codex while keeping maxCostUsd is rejected.
  assert.throws(
    () => saveRunnerProfiles(path, [{ ...claudeProfile, agent: 'codex' }, legacyCodex]),
    /max_cost_usd is only supported for claude_code and pi profiles/,
  )

  // Clearing maxCostUsd on the legacy codex profile succeeds, and re-adding it afterward is rejected.
  saveRunnerProfiles(path, [claudeProfile, { ...legacyCodex, maxCostUsd: undefined }])
  assert.throws(
    () => saveRunnerProfiles(path, [claudeProfile, legacyCodex]),
    /max_cost_usd is only supported for claude_code and pi profiles/,
  )
})
